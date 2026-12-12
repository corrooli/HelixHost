import AppKit
import AudioToolbox
import AudioUnit
import AVFoundation
import CoreAudioKit

/// Finds, instantiates and persists the Helix Native audio unit.
final class PluginHost {
    private(set) var unit: AVAudioUnit?
    private(set) var viewController: NSViewController?
    private(set) var name = "Helix Native"
    private var lastSaved: Data?
    /// Helix finishes initialising asynchronously; reading its state too early yields an empty preset.
    private var saveAllowedAfter = Date.distantFuture

    var au: AUAudioUnit? { unit?.auAudioUnit }

    private static var stateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HelixHost", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("PluginState.plist")
    }

    private static func fourCC(_ s: String) -> OSType {
        s.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    static func findHelix() -> AVAudioUnitComponent? {
        let mgr = AVAudioUnitComponentManager.shared()
        let exact = AudioComponentDescription(componentType: fourCC("aumf"), componentSubType: fourCC("6HPA"),
                                              componentManufacturer: fourCC("LSIX"), componentFlags: 0, componentFlagsMask: 0)
        if let c = mgr.components(matching: exact).first { return c }
        return mgr.components { c, _ in c.name.localizedCaseInsensitiveContains("Helix Native") }.first
    }

    func load(_ done: @escaping (Result<Void, Error>) -> Void) {
        guard let comp = Self.findHelix() else {
            done(.failure(HostError.message("Helix Native is not installed")))
            return
        }
        name = comp.name
        AVAudioUnit.instantiate(with: comp.audioComponentDescription, options: [.loadInProcess]) { [weak self] unit, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let unit else {
                    done(.failure(error ?? HostError.message("Could not load \(comp.name)")))
                    return
                }
                self.unit = unit
                self.restoreState()
                self.saveAllowedAfter = Date().addingTimeInterval(20)
                done(.success(()))
            }
        }
    }

    // MARK: State

    private var pendingState: [String: Any]?

    private func restoreState() {
        guard let au, let data = try? Data(contentsOf: Self.stateURL),
              let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        au.fullState = state
        pendingState = state      // Helix resets itself on its first allocateRenderResources; apply again then
        lastSaved = data
    }

    func reapplyStateAfterAllocation() {
        guard let au, let state = pendingState else { return }
        pendingState = nil
        au.fullState = state
    }

    func saveState(force: Bool = false) {
        guard force || Date() > saveAllowedAfter else { return }
        guard let au, let state = au.fullState,
              let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0),
              data != lastSaved else { return }
        do {
            try data.write(to: Self.stateURL, options: .atomic)
            lastSaved = data
            NSLog("HelixHost: saved plugin state (\(data.count) bytes)")
        } catch {
            NSLog("HelixHost: failed to save plugin state: \(error)")
        }
    }

    // MARK: UI

    func makeView(_ done: @escaping (NSView?) -> Void) {
        guard let unit else { done(nil); return }
        unit.auAudioUnit.requestViewController { [weak self] vc in
            DispatchQueue.main.async {
                guard let self else { return }
                if let vc {
                    self.viewController = vc
                    let v = vc.view
                    if v.frame.size.width < 10 || v.frame.size.height < 10 {
                        let p = vc.preferredContentSize
                        v.setFrameSize(p.width > 10 ? p : NSSize(width: 1000, height: 640))
                    }
                    done(v)
                } else {
                    done(Self.cocoaView(for: unit.audioUnit))
                }
            }
        }
    }

    /// Fallback for v2 units whose UI is not bridged by requestViewController.
    private static func cocoaView(for unit: AudioUnit) -> NSView? {
        var size: UInt32 = 0
        var writable: DarwinBoolean = false
        guard AudioUnitGetPropertyInfo(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &size, &writable) == noErr,
              size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, raw, &size) == noErr else { return nil }
        let info = raw.assumingMemoryBound(to: AudioUnitCocoaViewInfo.self).pointee
        let url = info.mCocoaAUViewBundleLocation.takeRetainedValue() as URL
        let className = info.mCocoaAUViewClass.takeRetainedValue() as String
        guard let bundle = Bundle(url: url), bundle.load(),
              let cls = bundle.classNamed(className) as? NSObject.Type else { return nil }
        // AUCocoaUIBase isn't visible to Swift; call -uiViewForAudioUnit:withSize: through the runtime.
        let factory = cls.init()
        let sel = NSSelectorFromString("uiViewForAudioUnit:withSize:")
        guard let method = class_getInstanceMethod(cls, sel) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, AudioUnit, NSSize) -> Unmanaged<NSView>?
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        return fn(factory, sel, unit, NSSize(width: 1000, height: 640))?.takeUnretainedValue()
    }
}
