import CoreAudio
import Foundation
import LiltCore

/// The few Core Audio reads and writes the output picker and the output peek need.
enum AudioDevices {
    struct Device: Equatable {
        let id: AudioObjectID
        let name: String
        let transport: AudioTransport

        var route: AudioRoute { AudioRoute(id: UInt32(id), name: name, transport: transport) }
    }

    /// The OSStatus from asking the HAL to notify on its own thread, once that request has been made.
    private(set) static var notificationThreadStatus: OSStatus?
    /// True when a read of the run-loop property after that request came back NULL.
    private(set) static var notificationThreadIsNull = false

    /// Ask Core Audio to deliver notifications on its own thread, before any listener is added.
    ///
    /// From 10.6 the HAL otherwise posts them on the main run loop in `com.apple.audio.CoreAudio`,
    /// a mode AppKit does not run. NULL puts them on the HAL's thread. The property is per process
    /// and is set only once, so a later listener cannot move it. It does not change the default
    /// device, the volume, or the device list. The value is a `CFRunLoopRef`.
    @discardableResult
    static func useHardwareNotificationThread() -> OSStatus {
        // A confirmed NULL read means the HAL is already on its own thread. A failed set is tried
        // again the next time, and the status kept here is the last set.
        if notificationThreadIsNull, let notificationThreadStatus { return notificationThreadStatus }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyRunLoop,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var runLoop: Unmanaged<CFRunLoop>?
        let status = AudioObjectSetPropertyData(system, &address, 0, nil,
                                                UInt32(MemoryLayout<Unmanaged<CFRunLoop>?>.size), &runLoop)
        notificationThreadStatus = status
        var size = UInt32(MemoryLayout<Unmanaged<CFRunLoop>?>.size)
        var read: Unmanaged<CFRunLoop>?
        let got = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &read)
        if let loop = read?.takeRetainedValue() {
            notificationThreadIsNull = false
            _ = loop
        } else {
            notificationThreadIsNull = got == noErr
        }
        return status
    }

    static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    struct Reading {
        var status: OSStatus
        var id: AudioObjectID?
    }

    static func defaultOutput() -> AudioObjectID? {
        readDefaultOutput().id
    }

    /// The default output device and the OSStatus of the read. `id` is nil when the read fails
    /// or the HAL reports an unknown device.
    static func readDefaultOutput() -> Reading {
        var address = defaultOutputAddress
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        guard status == noErr, id != kAudioObjectUnknown else { return Reading(status: status, id: nil) }
        return Reading(status: status, id: id)
    }

    /// Makes `id` the default output. The address, scope, element and size match a direct
    /// `AudioObjectSetPropertyData` of `kAudioHardwarePropertyDefaultOutputDevice`.
    /// A device that reports it cannot be the default is still written: the HAL accepts some of
    /// those, and the returned status says whether this one was.
    static func setDefaultOutput(_ id: AudioObjectID) -> OSStatus {
        var address = defaultOutputAddress
        var value = AudioDeviceID(id)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &value)
    }

    /// Devices that can play sound and are not hidden, in the order Core Audio lists them.
    static func outputs() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { hasOutputStreams($0) && !isHidden($0) }.compactMap(device)
    }

    static func device(_ id: AudioObjectID) -> Device? {
        guard let name = name(of: id) else { return nil }
        return Device(id: id, name: name, transport: AudioTransport(code: uint32(id, kAudioDevicePropertyTransportType) ?? 0))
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

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func name(of id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
        let text = value as String
        return text.isEmpty ? nil : text
    }
}
