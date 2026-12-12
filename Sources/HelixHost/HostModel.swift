import AppKit
import AVFoundation
import Combine
import CoreAudio

struct HostSettings: Codable, Equatable {
    var inputUID: String?
    var outputUID: String?
    var inLeft = 0, inRight = 0          // default: input 1, mono → both sides
    var outLeft = 0, outRight = 1
    var sampleRate: Double?
    var bufferFrames = 128
    var powered = true

    private static let key = "HostSettings.v1"

    static func load() -> HostSettings {
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(HostSettings.self, from: d) else { return HostSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

enum PluginPhase: Equatable {
    case loading, ready, failed(String)
}

final class HostModel: ObservableObject {
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var settings: HostSettings
    @Published private(set) var running = false
    @Published private(set) var message: String?
    @Published private(set) var sampleRate: Double = 0
    @Published private(set) var bufferFrames = 0
    @Published private(set) var latencyMs: Double = 0
    @Published private(set) var plugin: PluginPhase = .loading
    @Published private(set) var activeInput: AudioDevice?
    @Published private(set) var activeOutput: AudioDevice?

    let engine = AudioHost()
    let host = PluginHost()
    let meters: MeterModel

    var onPluginView: ((NSView?) -> Void)?

    private var deviceSignature: [String] = []
    private var devicesListener: AudioObjectPropertyListenerBlock?
    private var pendingDeviceCheck: DispatchWorkItem?
    private var autosave: Timer?

    init() {
        var s = HostSettings.load()
        s.powered = true            // always launch ready to play; standby is per session
        settings = s
        meters = MeterModel(ctx: engine.ctx)
        refreshDevices()
        listenForDevices()
        engine.onExternalChange = { [weak self] in self?.restart() }
        engine.onAllocated = { [weak self] in self?.host.reapplyStateAfterAllocation() }
    }

    // MARK: Lifecycle

    func boot() {
        requestMicAccess { [weak self] in
            guard let self else { return }
            self.host.load { result in
                switch result {
                case .success:
                    self.plugin = .ready
                    self.restart()
                    self.host.makeView { self.onPluginView?($0) }
                case .failure(let e):
                    self.plugin = .failed(e.localizedDescription)
                    self.onPluginView?(nil)
                }
            }
        }
        autosave = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.host.saveState() }
    }

    func shutdown() {
        host.saveState(force: plugin == .ready)
        engine.stop()
    }

    private func requestMicAccess(_ then: @escaping () -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: then()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async(execute: then) }
        default:
            message = "Microphone access denied — enable HelixHost in System Settings › Privacy"
            then()
        }
    }

    // MARK: Engine

    func restart() {
        engine.stop()
        running = false
        meters.reset()
        guard settings.powered else {
            // Standby: no device IO, but keep Helix prepared so its editor stays live (it greys out otherwise).
            if let au = host.au, let out = resolve(output: true) {
                try? engine.prepare(au, sampleRate: settings.sampleRate ?? HAL.sampleRate(out.id))
            }
            return
        }
        guard plugin == .ready else { return }
        guard let out = resolve(output: true) else { message = "No output device"; return }
        let inp = resolve(output: false)

        var s = settings
        let inCh = inp?.inputChannels ?? 0
        if s.inLeft >= inCh || s.inRight >= inCh { s.inLeft = 0; s.inRight = 0 }
        if s.outRight >= out.outputChannels { s.outLeft = 0; s.outRight = min(1, out.outputChannels - 1) }

        let cfg = AudioHost.Config(input: inp, output: out,
                                   inLeft: s.inLeft, inRight: s.inRight,
                                   outLeft: s.outLeft, outRight: s.outRight,
                                   sampleRate: s.sampleRate, bufferFrames: s.bufferFrames)
        do {
            let r = try engine.start(cfg, au: host.au)
            sampleRate = r.sampleRate
            bufferFrames = r.bufferFrames
            latencyMs = r.latencyMs
            activeInput = inp
            activeOutput = out
            running = true
            if message?.hasPrefix("Microphone") != true { message = nil }
        } catch {
            message = error.localizedDescription
        }
    }

    func togglePower() {
        update { $0.powered.toggle() }
    }

    private func update(_ change: (inout HostSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        settings = s
        s.save()
        restart()
    }

    // MARK: Devices

    private func resolve(output: Bool) -> AudioDevice? {
        let list = output ? outputs : inputs
        if let uid = output ? settings.outputUID : settings.inputUID, let d = list.first(where: { $0.uid == uid }) { return d }
        let def = HAL.defaultDevice(input: !output)
        return list.first { $0.id == def } ?? list.first
    }

    private func refreshDevices() {
        let all = HAL.allDevices()
        inputs = all.filter { $0.inputChannels > 0 }
        outputs = all.filter { $0.outputChannels > 0 }
        deviceSignature = all.map { "\($0.uid):\($0.inputChannels):\($0.outputChannels)" }.sorted()
    }

    private func listenForDevices() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleDeviceCheck() }
        var a = HAL.addr(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        devicesListener = block
    }

    private func scheduleDeviceCheck() {
        pendingDeviceCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let old = self.deviceSignature
            self.refreshDevices()
            guard old != self.deviceSignature else { return }   // our own aggregate churn is filtered out
            let wantIn = self.resolve(output: false)?.uid, wantOut = self.resolve(output: true)?.uid
            if !self.running || wantIn != self.activeInput?.uid || wantOut != self.activeOutput?.uid {
                self.restart()
            }
        }
        pendingDeviceCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    // MARK: Menus

    var pluginError: String? {
        if case .failed(let m) = plugin { return m }
        return nil
    }

    var inputLabel: String { activeInput?.name ?? resolve(output: false)?.name ?? "No Input" }
    var outputLabel: String { activeOutput?.name ?? resolve(output: true)?.name ?? "No Output" }

    var inputRouteLabel: String {
        settings.inLeft == settings.inRight ? "IN \(settings.inLeft + 1)" : "IN \(settings.inLeft + 1)+\(settings.inRight + 1)"
    }
    var outputRouteLabel: String { "OUT \(settings.outLeft + 1)–\(settings.outRight + 1)" }

    func inputMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(.sectionHeader(title: "Input Device"))
        let current = resolve(output: false)?.uid
        for d in inputs {
            m.addItem(ActionItem(d.name, checked: d.uid == current) { [weak self] in
                self?.update { s in
                    if s.inputUID != d.uid { s.inLeft = 0; s.inRight = 0 }
                    s.inputUID = d.uid
                }
            })
        }
        if let dev = resolve(output: false), dev.inputChannels > 0 {
            m.addItem(.separator())
            m.addItem(.sectionHeader(title: "Guitar Channel"))
            for c in 0..<dev.inputChannels {
                m.addItem(ActionItem("Input \(c + 1)  ·  mono", checked: settings.inLeft == c && settings.inRight == c) { [weak self] in
                    self?.update { $0.inLeft = c; $0.inRight = c }
                })
            }
            if dev.inputChannels > 1 {
                for c in stride(from: 0, to: dev.inputChannels - 1, by: 2) {
                    m.addItem(ActionItem("Inputs \(c + 1)+\(c + 2)  ·  stereo", checked: settings.inLeft == c && settings.inRight == c + 1) { [weak self] in
                        self?.update { $0.inLeft = c; $0.inRight = c + 1 }
                    })
                }
            }
        }
        return m
    }

    func outputMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(.sectionHeader(title: "Output Device"))
        let current = resolve(output: true)?.uid
        for d in outputs {
            m.addItem(ActionItem(d.name, checked: d.uid == current) { [weak self] in
                self?.update { s in
                    if s.outputUID != d.uid { s.outLeft = 0; s.outRight = min(1, d.outputChannels - 1) }
                    s.outputUID = d.uid
                }
            })
        }
        if let dev = resolve(output: true), dev.outputChannels > 2 {
            m.addItem(.separator())
            m.addItem(.sectionHeader(title: "Output Pair"))
            for c in stride(from: 0, to: dev.outputChannels - 1, by: 2) {
                m.addItem(ActionItem("Outputs \(c + 1)–\(c + 2)", checked: settings.outLeft == c) { [weak self] in
                    self?.update { $0.outLeft = c; $0.outRight = c + 1 }
                })
            }
        }
        return m
    }

    func rateMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(.sectionHeader(title: "Sample Rate"))
        var rates = Set<Double>()
        if let o = resolve(output: true) { rates = Set(HAL.availableRates(o.id)) }
        if let i = resolve(output: false), i.uid != resolve(output: true)?.uid {
            rates.formIntersection(HAL.availableRates(i.id))
        }
        for r in rates.sorted() {
            m.addItem(ActionItem(Self.rateText(r) + " kHz", checked: r == sampleRate) { [weak self] in
                self?.update { $0.sampleRate = r }
            })
        }
        return m
    }

    func bufferMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(.sectionHeader(title: "Buffer Size"))
        let range = resolve(output: true).map { HAL.bufferRange($0.id) } ?? 16...4096
        let sr = sampleRate > 0 ? sampleRate : 48000
        for b in [16, 32, 64, 128, 256, 512, 1024] where range.contains(b) {
            let ms = String(format: "%.1f ms", Double(b) / sr * 1000)
            let item = ActionItem("\(b) samples", checked: b == bufferFrames) { [weak self] in
                self?.update { $0.bufferFrames = b }
            }
            item.attributedTitle = Self.twoPart("\(b) samples", ms)
            m.addItem(item)
        }
        return m
    }

    static func rateText(_ r: Double) -> String {
        let k = r / 1000
        return k == k.rounded() ? String(Int(k)) : String(format: "%.1f", k)
    }

    private static func twoPart(_ a: String, _ b: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: a, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        s.append(NSAttributedString(string: "   " + b, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return s
    }
}

final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

/// Polls the IO thread's peak values at display rate and applies meter ballistics.
final class MeterModel: ObservableObject {
    struct Channel: Equatable {
        var level: Double = 0     // 0…1, display scale
        var peak: Double = 0
        var clip = false
    }

    @Published private(set) var input = Channel()
    @Published private(set) var output = Channel()

    private let ctx: RTContext
    private var timer: Timer?
    private var peakAge: [Double] = [0, 0]
    private var clipAge: [Double] = [0, 0]
    private static let floorDB = -54.0

    init(ctx: RTContext) {
        self.ctx = ctx
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func reset() {
        input = Channel(); output = Channel()
    }

    private func tick() {
        let a = Double(ctx.meters[0]); ctx.meters[0] = 0
        let b = Double(ctx.meters[1]); ctx.meters[1] = 0
        let ni = step(input, raw: a, idx: 0)
        let no = step(output, raw: b, idx: 1)
        if ni != input { input = ni }
        if no != output { output = no }
    }

    private func step(_ c: Channel, raw: Double, idx: Int) -> Channel {
        let db = raw > 0 ? 20 * log10(raw) : -120
        let target = max(0, min(1, (db - Self.floorDB) / -Self.floorDB))
        var n = c
        n.level = target > c.level ? target : max(target, c.level - 0.035)   // fast attack, smooth fall
        if target >= c.peak { n.peak = target; peakAge[idx] = 0 } else {
            peakAge[idx] += 1
            if peakAge[idx] > 30 { n.peak = max(n.level, c.peak - 0.02) }
        }
        if raw >= 0.989 { clipAge[idx] = 0; n.clip = true } else {
            clipAge[idx] += 1
            if clipAge[idx] > 60 { n.clip = false }
        }
        if n.level < 0.002 { n.level = 0 }
        return n
    }
}
