import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// Everything the real-time IO thread touches. Preallocated; no locks, no allocation in `process`.
final class RTContext {
    static let maxFrames = 4096

    let inL = UnsafeMutablePointer<Float>.allocate(capacity: RTContext.maxFrames)
    let inR = UnsafeMutablePointer<Float>.allocate(capacity: RTContext.maxFrames)
    let outL = UnsafeMutablePointer<Float>.allocate(capacity: RTContext.maxFrames)
    let outR = UnsafeMutablePointer<Float>.allocate(capacity: RTContext.maxFrames)
    /// [inputPeak, outputPeak] — written by IO thread (max-hold), read+reset by UI.
    let meters = UnsafeMutablePointer<Float>.allocate(capacity: 2)

    // Routing, as global channel indices on the IO device. -1 = none.
    var inLeft = -1, inRight = -1, outLeft = 0, outRight = 1
    var renderBlock: AURenderBlock?
    var sampleTime: Float64 = 0

    private let outABL = AudioBufferList.allocate(maximumBuffers: 2)
    private var pull: AURenderPullInputBlock!

    init() {
        for p in [inL, inR, outL, outR] { p.initialize(repeating: 0, count: Self.maxFrames) }
        meters.initialize(repeating: 0, count: 2)
        pull = { [unowned self] _, _, frames, _, inputData in
            var abl = UnsafeMutableAudioBufferListPointer(inputData)
            let n = Int(frames)
            if abl.count > 0 { Self.fill(&abl[0], self.inL, n) }
            if abl.count > 1 { Self.fill(&abl[1], self.inR, n) }
            return noErr
        }
    }

    @inline(__always)
    private static func fill(_ b: inout AudioBuffer, _ src: UnsafeMutablePointer<Float>, _ n: Int) {
        if let d = b.mData { if d != UnsafeMutableRawPointer(src) { memcpy(d, src, n * 4) } }
        else { b.mData = UnsafeMutableRawPointer(src) }
        b.mDataByteSize = UInt32(n * 4)
    }

    @inline(__always)
    private static func fetch(_ list: UnsafeMutableAudioBufferListPointer, _ ch: Int, _ dst: UnsafeMutablePointer<Float>, _ n: Int) {
        if ch >= 0 {
            var base = 0
            for b in list {
                let c = Int(b.mNumberChannels)
                if ch < base + c, let d = b.mData?.assumingMemoryBound(to: Float.self) {
                    let off = ch - base
                    if c == 1 { memcpy(dst, d, n * 4) } else { for i in 0..<n { dst[i] = d[i * c + off] } }
                    return
                }
                base += c
            }
        }
        memset(dst, 0, n * 4)
    }

    @inline(__always)
    private static func store(_ list: UnsafeMutableAudioBufferListPointer, _ ch: Int, _ src: UnsafePointer<Float>, _ n: Int) {
        guard ch >= 0 else { return }
        var base = 0
        for b in list {
            let c = Int(b.mNumberChannels)
            if ch < base + c {
                guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { return }
                let off = ch - base
                if c == 1 { memcpy(d, src, n * 4) } else { for i in 0..<n { d[i * c + off] = src[i] } }
                return
            }
            base += c
        }
    }

    @inline(__always)
    private static func peak(_ p: UnsafePointer<Float>, _ n: Int) -> Float {
        var m: Float = 0
        vDSP_maxmgv(p, 1, &m, vDSP_Length(n))
        return m
    }

    func process(_ inList: UnsafePointer<AudioBufferList>, _ outList: UnsafeMutablePointer<AudioBufferList>) {
        let outs = UnsafeMutableAudioBufferListPointer(outList)
        var frames = 0
        for b in outs where b.mNumberChannels > 0 {
            frames = Int(b.mDataByteSize) / (4 * Int(b.mNumberChannels)); break
        }
        for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        guard frames > 0, frames <= Self.maxFrames else { return }

        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inList))
        Self.fetch(ins, inLeft, inL, frames)
        if inRight == inLeft { memcpy(inR, inL, frames * 4) } else { Self.fetch(ins, inRight, inR, frames) }
        meters[0] = max(meters[0], max(Self.peak(inL, frames), Self.peak(inR, frames)))

        guard let render = renderBlock else { sampleTime += Float64(frames); return }

        outABL[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: UnsafeMutableRawPointer(outL))
        outABL[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: UnsafeMutableRawPointer(outR))
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mSampleTime = sampleTime
        ts.mFlags = .sampleTimeValid
        let st = render(&flags, &ts, AUAudioFrameCount(frames), 0, outABL.unsafeMutablePointer, pull)
        sampleTime += Float64(frames)
        guard st == noErr,
              let l = outABL[0].mData?.assumingMemoryBound(to: Float.self),
              let r = outABL[1].mData?.assumingMemoryBound(to: Float.self) else { return }

        meters[1] = max(meters[1], max(Self.peak(l, frames), Self.peak(r, frames)))
        Self.store(outs, outLeft, l, frames)
        Self.store(outs, outRight, r, frames)
    }
}

/// Owns the Core Audio device IO (one IOProc, optionally on a private aggregate device).
final class AudioHost {
    struct Config {
        var input: AudioDevice?
        var output: AudioDevice
        var inLeft: Int, inRight: Int
        var outLeft: Int, outRight: Int
        var sampleRate: Double?
        var bufferFrames: Int
    }

    struct Running {
        var sampleRate: Double
        var bufferFrames: Int
        var latencyMs: Double
    }

    let ctx = RTContext()
    var onExternalChange: (() -> Void)?
    /// Called after the AU's render resources are (re)allocated, before audio starts.
    var onAllocated: (() -> Void)?

    private var procID: AudioDeviceIOProcID?
    private var ioDevice = AudioDeviceID(0)
    private var aggregate = AudioDeviceID(0)
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var runningRate: Double = 0
    private var auRate: Double = 0
    private var activity: NSObjectProtocol?

    var isRunning: Bool { procID != nil }

    func start(_ cfg: Config, au: AUAudioUnit?) throws -> Running {
        stop()

        var io = cfg.output.id
        var outOffset = 0
        let wantRate = cfg.sampleRate ?? HAL.sampleRate(cfg.output.id)

        if let input = cfg.input, input.uid != cfg.output.uid {
            HAL.setSampleRate(cfg.output.id, wantRate)
            HAL.setSampleRate(input.id, wantRate)
            aggregate = try HAL.createAggregate(inputUID: input.uid, outputUID: cfg.output.uid)
            io = aggregate
            outOffset = input.outputChannels   // input device's outputs come first in the aggregate
            HAL.setSampleRate(io, wantRate)
        } else {
            HAL.setSampleRate(io, wantRate)
        }

        HAL.setBufferSize(io, cfg.bufferFrames)
        let sr = HAL.sampleRate(io)
        let frames = HAL.bufferSize(io)
        guard sr > 0 else { cleanupAggregate(); throw HostError.message("Device has no sample rate") }

        if let au {
            do { try prepare(au, sampleRate: sr) } catch { cleanupAggregate(); throw error }
            ctx.renderBlock = au.renderBlock
        } else {
            ctx.renderBlock = nil
        }

        if cfg.input != nil {
            ctx.inLeft = cfg.inLeft
            ctx.inRight = cfg.inRight
        } else {
            ctx.inLeft = -1; ctx.inRight = -1
        }
        ctx.outLeft = cfg.outLeft + outOffset
        ctx.outRight = cfg.outRight + outOffset
        ctx.sampleTime = 0

        let ctx = self.ctx
        var pid: AudioDeviceIOProcID?
        var st = AudioDeviceCreateIOProcIDWithBlock(&pid, io, nil) { _, inData, _, outData, _ in
            ctx.process(inData, outData)
        }
        guard st == noErr, let pid else { cleanupAggregate(); throw HostError.coreAudio("Could not open audio device", st) }
        st = AudioDeviceStart(io, pid)
        guard st == noErr else {
            AudioDeviceDestroyIOProcID(io, pid)
            cleanupAggregate()
            throw HostError.coreAudio("Could not start audio device", st)
        }
        procID = pid
        ioDevice = io
        runningRate = sr
        addRateListener()
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                         reason: "Live guitar processing")

        let auLatency = (au?.latency ?? 0) * sr
        let total = Double(2 * frames + HAL.latencyFrames(io, input: true) + HAL.latencyFrames(io, input: false)) + auLatency
        return Running(sampleRate: sr, bufferFrames: frames, latencyMs: total / sr * 1000)
    }

    func stop() {
        removeRateListener()
        if let pid = procID {
            AudioDeviceStop(ioDevice, pid)
            AudioDeviceDestroyIOProcID(ioDevice, pid)
            procID = nil
        }
        cleanupAggregate()
        ioDevice = 0
        ctx.renderBlock = nil
        ctx.meters[0] = 0; ctx.meters[1] = 0
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    private func cleanupAggregate() {
        if aggregate != 0 { HAL.destroyAggregate(aggregate); aggregate = 0 }
    }

    private func prepare(_ au: AUAudioUnit, sampleRate: Double) throws {
        if au.renderResourcesAllocated {
            if auRate == sampleRate { return }
            au.deallocateRenderResources()
        }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw HostError.message("Bad audio format")
        }
        if au.inputBusses.count > 0 { try au.inputBusses[0].setFormat(fmt) }
        try au.outputBusses[0].setFormat(fmt)
        au.maximumFramesToRender = AUAudioFrameCount(RTContext.maxFrames)
        try au.allocateRenderResources()
        auRate = sampleRate
        onAllocated?()
    }

    private func addRateListener() {
        let dev = ioDevice
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isRunning else { return }
            if HAL.sampleRate(dev) != self.runningRate { self.onExternalChange?() }
        }
        var a = HAL.addr(kAudioDevicePropertyNominalSampleRate)
        if AudioObjectAddPropertyListenerBlock(dev, &a, .main, block) == noErr { rateListener = block }
    }

    private func removeRateListener() {
        guard let block = rateListener, ioDevice != 0 else { return }
        var a = HAL.addr(kAudioDevicePropertyNominalSampleRate)
        AudioObjectRemovePropertyListenerBlock(ioDevice, &a, .main, block)
        rateListener = nil
    }
}
