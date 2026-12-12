import CoreAudio
import AudioToolbox
import Foundation

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let inputChannels: Int
    let outputChannels: Int
}

/// Thin helpers over the Core Audio HAL property API.
enum HAL {
    static let ownAggregatePrefix = "com.helixhost.aggregate"

    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func get<T>(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress, default def: T) -> T {
        var a = address
        var value = def
        var size = UInt32(MemoryLayout<T>.size)
        let st = AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value)
        return st == noErr ? value : def
    }

    @discardableResult
    static func set<T>(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = address
        var v = value
        return AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func array<T>(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress, of: T.Type) -> [T] {
        var a = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let buf = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { buf.deallocate() }
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, buf) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: buf, count: count))
    }

    static func channelCount(_ dev: AudioDeviceID, input: Bool) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration,
                     input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func allDevices() -> [AudioDevice] {
        let ids = array(AudioObjectID(kAudioObjectSystemObject), addr(kAudioHardwarePropertyDevices), of: AudioDeviceID.self)
        return ids.compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix(ownAggregatePrefix) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? "Unknown"
            return AudioDevice(id: id, uid: uid, name: name,
                               inputChannels: channelCount(id, input: true),
                               outputChannels: channelCount(id, input: false))
        }
    }

    static func defaultDevice(input: Bool) -> AudioDeviceID {
        get(AudioObjectID(kAudioObjectSystemObject),
            addr(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice),
            default: AudioDeviceID(0))
    }

    // MARK: Clock / buffer

    static func sampleRate(_ dev: AudioDeviceID) -> Double {
        get(dev, addr(kAudioDevicePropertyNominalSampleRate), default: Float64(0))
    }

    static func setSampleRate(_ dev: AudioDeviceID, _ sr: Double) {
        guard sampleRate(dev) != sr else { return }
        set(dev, addr(kAudioDevicePropertyNominalSampleRate), Float64(sr))
        let deadline = Date().addingTimeInterval(1.5)
        while sampleRate(dev) != sr && Date() < deadline { usleep(15_000) }
    }

    static func availableRates(_ dev: AudioDeviceID) -> [Double] {
        let ranges = array(dev, addr(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self)
        let common: [Double] = [44100, 48000, 88200, 96000, 176400, 192000]
        return common.filter { r in ranges.contains { $0.mMinimum <= r && r <= $0.mMaximum } }
    }

    static func bufferSize(_ dev: AudioDeviceID) -> Int {
        Int(get(dev, addr(kAudioDevicePropertyBufferFrameSize), default: UInt32(0)))
    }

    static func setBufferSize(_ dev: AudioDeviceID, _ frames: Int) {
        set(dev, addr(kAudioDevicePropertyBufferFrameSize), UInt32(frames))
    }

    static func bufferRange(_ dev: AudioDeviceID) -> ClosedRange<Int> {
        let r = get(dev, addr(kAudioDevicePropertyBufferFrameSizeRange), default: AudioValueRange(mMinimum: 16, mMaximum: 4096))
        return Int(r.mMinimum)...max(Int(r.mMinimum), Int(r.mMaximum))
    }

    /// One-way latency of a device in frames for a scope (excluding the buffer itself).
    static func latencyFrames(_ dev: AudioDeviceID, input: Bool) -> Int {
        let scope = input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
        let lat = get(dev, addr(kAudioDevicePropertyLatency, scope), default: UInt32(0))
        let safety = get(dev, addr(kAudioDevicePropertySafetyOffset, scope), default: UInt32(0))
        var streamLat: UInt32 = 0
        let streams = array(dev, addr(kAudioDevicePropertyStreams, scope), of: AudioStreamID.self)
        if let s = streams.first { streamLat = get(s, addr(kAudioStreamPropertyLatency), default: UInt32(0)) }
        return Int(lat + safety + streamLat)
    }

    // MARK: Aggregate (for separate input + output devices)

    static func createAggregate(inputUID: String, outputUID: String) throws -> AudioDeviceID {
        let desc: [String: Any] = [
            "name": "HelixHost I/O",
            "uid": "\(ownAggregatePrefix).\(UUID().uuidString)",
            "private": 1,
            "stacked": 0,
            "master": outputUID,
            "clock": outputUID,
            "subdevices": [
                ["uid": inputUID, "drift": 1],
                ["uid": outputUID, "drift": 0],
            ],
        ]
        var id = AudioDeviceID(0)
        let st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &id)
        guard st == noErr, id != 0 else { throw HostError.coreAudio("Could not combine input and output devices", st) }
        // The aggregate comes alive asynchronously.
        let deadline = Date().addingTimeInterval(2)
        while (channelCount(id, input: true) == 0 || channelCount(id, input: false) == 0) && Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, false)
        }
        return id
    }

    static func destroyAggregate(_ id: AudioDeviceID) {
        AudioHardwareDestroyAggregateDevice(id)
    }
}

enum HostError: LocalizedError {
    case coreAudio(String, OSStatus)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .coreAudio(let m, let st): return "\(m) (\(st))"
        case .message(let m): return m
        }
    }
}
