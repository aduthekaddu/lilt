import CoreAudio
import Foundation
import LiltCore

/// The few Core Audio reads and writes the output picker and the output peek need.
enum AudioDevices {
    struct Device: Equatable {
        let id: AudioObjectID
        let name: String
        let transport: AudioTransport
    }

    static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultOutput() -> AudioObjectID? {
        var address = defaultOutputAddress
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    @discardableResult
    static func setDefaultOutput(_ id: AudioObjectID) -> Bool {
        var address = defaultOutputAddress
        var value = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &value) == noErr
    }

    /// Devices the output menu can offer, in the order Core Audio lists them.
    /// The current default, when it is among them, is checked.
    static func outputs() -> [(device: Device, checked: Bool)] {
        let seen: [(device: Device, candidate: OutputMenu.Candidate)] = list(kAudioHardwarePropertyDevices).compactMap { id in
            guard !isHidden(id), let device = device(id) else { return nil }
            return (device, OutputMenu.Candidate(id: id, canBeDefault: canBeDefaultOutput(id), hasOutputStreams: hasOutputStreams(id)))
        }
        let listed = OutputMenu.choosable(seen.map(\.candidate), current: defaultOutput())
        return listed.compactMap { row in
            seen.first { $0.candidate.id == row.id }.map { (device: $0.device, checked: row.checked) }
        }
    }

    /// The Bluetooth devices that sound can go to, with what tells them from others of the same name.
    static func bluetoothOutputs() -> [DeviceReadings.Sound] { list(kAudioHardwarePropertyDevices).compactMap(bluetoothOutput) }

    /// Nil for a device that is not one.
    static func bluetoothOutput(_ id: AudioObjectID) -> DeviceReadings.Sound? {
        guard !isHidden(id), let device = device(id), device.transport == .bluetooth, hasOutputStreams(id) else { return nil }
        return DeviceReadings.Sound(output: id, name: device.name, uid: string(id, kAudioDevicePropertyDeviceUID))
    }

    /// Whether a helper of this app has its sound open. Browsers such as Chrome play through one, and close the sound
    /// 10 s after the last tab stops. An app that plays by itself says nothing here: VLC keeps its sound open while it is paused.
    static func helperPlays(_ bundleID: String) -> Bool {
        list(kAudioHardwarePropertyProcessObjectList).contains { process in
            string(process, kAudioProcessPropertyBundleID).map { isHelper($0, of: bundleID) } == true
                && uint32(process, kAudioProcessPropertyIsRunningOutput) == 1
        }
    }

    /// By name. Chrome Beta is `com.google.Chrome.beta`, so the start of the name alone would take it for Chrome.
    static func isHelper(_ process: String, of bundleID: String) -> Bool { process.hasPrefix(bundleID + ".helper") }

    /// The objects of one kind that Core Audio knows.
    private static func list(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func device(_ id: AudioObjectID) -> Device? {
        guard let name = name(of: id) else { return nil }
        return Device(id: id, name: name, transport: AudioTransport(code: uint32(id, kAudioDevicePropertyTransportType) ?? 0))
    }

    /// Seconds until a sound that is played now is heard. Wireless headphones can take a fifth of a second.
    static func outputDelay() -> TimeInterval {
        guard let id = defaultOutput() else { return 0 }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr, rate > 0 else { return 0 }
        let frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize]
            .reduce(0.0) { $0 + Double(uint32(id, $1, scope: kAudioDevicePropertyScopeOutput) ?? 0) }
        return min(0.5, frames / rate)
    }

    private static func hasOutputStreams(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func isHidden(_ id: AudioObjectID) -> Bool {
        (uint32(id, kAudioDevicePropertyIsHidden) ?? 0) != 0
    }

    /// Output scope. Nil when the flag cannot be read, so the menu keeps the device.
    /// Zero means Core Audio will ignore a request to make it the default output.
    private static func canBeDefaultOutput(_ id: AudioObjectID) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceCanBeDefaultDevice,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(id, &address),
              AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func name(of id: AudioObjectID) -> String? { string(id, kAudioObjectPropertyName) }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
        let text = value as String
        return text.isEmpty ? nil : text
    }
}
