import CoreAudio
import Foundation
import TunerDSP

/// An input device as the menu shows it.
struct InputDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let channelNames: [String]          // one per input channel, "" when the device gives none
    let streams: [Int]                  // channels in each input buffer
    let external: Bool                  // a real interface (USB, Thunderbolt, FireWire, PCI...)

    var channels: Int { channelNames.count }

    /// Buffer, stride and offset of a 1-based channel.
    func location(of channel: Int) -> (buffer: Int, stride: Int, offset: Int)? {
        var c = channel - 1
        for (b, n) in streams.enumerated() {
            if c < n { return (b, n, c) }
            c -= n
        }
        return nil
    }

    /// The instrument input: a channel named like one, otherwise 2 (Scarlett Solo/2i2: input 2 is the
    /// instrument jack on the Solo), otherwise 1.
    var defaultChannel: Int {
        if let i = channelNames.firstIndex(where: { n in ["inst", "guitar", "hi-z", "hiz"].contains { n.lowercased().contains($0) } }) {
            return i + 1
        }
        return channels >= 2 ? 2 : 1
    }
}

enum HAL {
    static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func get<T: BitwiseCopyable>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ fallback: T) -> T {
        var a = address(sel, scope), v = fallback, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : fallback
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> String? {
        var a = address(sel, scope, element)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ref) == noErr, let r = ref else { return nil }
        return r.takeRetainedValue() as String
    }

    static func deviceIDs() -> [AudioObjectID] {
        var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func inputStreams(_ dev: AudioObjectID) -> [Int] {
        var a = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    static func inputDevices() -> [InputDevice] {
        deviceIDs().compactMap { id in
            let streams = inputStreams(id)
            let n = streams.reduce(0, +)
            guard n > 0, get(id, kAudioDevicePropertyIsHidden, UInt32(0)) == 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? "Input"
            let transport = get(id, kAudioDevicePropertyTransportType, UInt32(0))
            let external = ![kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate,
                             kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeUnknown, kAudioDeviceTransportTypeContinuityCaptureWired,
                             kAudioDeviceTransportTypeContinuityCaptureWireless, kAudioDeviceTransportTypeBluetooth,
                             kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeAirPlay].contains(transport)
            let names = (1...n).map { string(id, kAudioObjectPropertyElementName, scope: kAudioObjectPropertyScopeInput, element: UInt32($0)) ?? "" }
            return InputDevice(id: id, uid: uid, name: name, channelNames: names, streams: streams, external: external)
        }
    }

    static func defaultInput() -> AudioObjectID { get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0)) }
    static func sampleRate(_ dev: AudioObjectID) -> Double { get(dev, kAudioDevicePropertyNominalSampleRate, Float64(0)) }
}

/// Reads one input channel into the feed. Never sets the device's sample rate, buffer size or the
/// system's default input (Logic shares the interface), and its output streams are switched off.
final class InputCapture {
    let feed: OpaquePointer = tf_create()!
    private(set) var device: InputDevice?
    private(set) var channel = 0
    private var proc: AudioDeviceIOProcID?
    private var rateListener: AudioObjectPropertyListenerBlock?
    var running: Bool { proc != nil }
    /// Called on the main queue when the device's sample rate changes. The owner restarts the capture
    /// (stopping its analysis first), so the feed is never reconfigured while it is being read.
    var onRateChange: (() -> Void)?
    /// OSStatus of switching off the output streams (0 = done; also 0 when the device has none).
    private(set) var streamUsageStatus: OSStatus = 0

    deinit { stop(); tf_destroy(feed) }

    @discardableResult
    func start(_ dev: InputDevice, channel ch: Int) -> Bool {
        stop()
        guard let loc = dev.location(of: ch) else { return false }
        tf_configure(feed, HAL.sampleRate(dev.id))
        tf_set_channel(feed, Int32(loc.buffer), Int32(loc.stride), Int32(loc.offset))
        var id: AudioDeviceIOProcID?
        guard tf_create_ioproc(dev.id, feed, &id) == noErr, let id else { return false }
        streamUsageStatus = tf_set_stream_usage(dev.id, id, Int32(loc.buffer))
        guard AudioDeviceStart(dev.id, id) == noErr else { AudioDeviceDestroyIOProcID(dev.id, id); return false }
        proc = id; device = dev; channel = ch
        // the interface's rate changed (Logic, Audio MIDI Setup): filters and decimation follow
        var a = HAL.address(kAudioDevicePropertyNominalSampleRate)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onRateChange?() }
        AudioObjectAddPropertyListenerBlock(dev.id, &a, .main, block)
        rateListener = block
        return true
    }

    func stop() {
        guard let dev = device else { return }
        if let p = proc { AudioDeviceStop(dev.id, p); AudioDeviceDestroyIOProcID(dev.id, p) }
        if let l = rateListener { var a = HAL.address(kAudioDevicePropertyNominalSampleRate); AudioObjectRemovePropertyListenerBlock(dev.id, &a, .main, l) }
        proc = nil; rateListener = nil; device = nil
    }
}
