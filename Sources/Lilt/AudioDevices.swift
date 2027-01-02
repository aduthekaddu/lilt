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
            guard !isHidden(id), !isOwn(id), let device = device(id) else { return nil }
            return (device, OutputMenu.Candidate(id: id, canBeDefault: canBeDefaultOutput(id), hasOutputStreams: hasOutputStreams(id)))
        }
        let listed = OutputMenu.choosable(seen.map(\.candidate), current: defaultOutput())
        return listed.compactMap { row in
            seen.first { $0.candidate.id == row.id }.map { (device: $0.device, checked: row.checked) }
        }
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

    /// The programs that have the sound open, with who they belong to, and without Lilt itself.
    static func processes() -> [SoundProcess] {
        list(kAudioHardwarePropertyProcessObjectList).compactMap { id in
            guard let pid = uint32(id, kAudioProcessPropertyPID).map(pid_t.init(bitPattern:)), pid != getpid(), let owner = ProcessOwner.of(pid) else { return nil }
            return SoundProcess(id: id, owner: owner, isPlaying: uint32(id, kAudioProcessPropertyIsRunningOutput) == 1,
                                device: objects(kAudioProcessPropertyDevices, of: id, scope: kAudioObjectPropertyScopeOutput).first)
        }
    }

    /// The programs through which an app plays. Empty when it has none open, or nobody said which app it is.
    static func programs(of player: String?, among processes: [SoundProcess]) -> [AudioObjectID] {
        guard let player else { return [] }
        let owners = Set(processes.map(\.owner)).filter { Bundle(path: $0)?.bundleIdentifier == player }
        return processes.filter { owners.contains($0.owner) }.map(\.id).sorted()
    }

    /// What Core Audio calls Lilt itself. Nil until it played something.
    static var ownProcess: AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = getpid(), id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// The objects of one kind that Core Audio knows.
    private static func list(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] { objects(selector, of: AudioObjectID(kAudioObjectSystemObject)) }

    private static func objects(_ selector: AudioObjectPropertySelector, of id: AudioObjectID, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func device(_ id: AudioObjectID) -> Device? {
        guard let name = name(of: id) else { return nil }
        return Device(id: id, name: name, transport: AudioTransport(code: uint32(id, kAudioDevicePropertyTransportType) ?? 0))
    }

    /// Seconds until a sound that is played now is heard. Wireless headphones can take a fifth of a second.
    static func outputDelay() -> TimeInterval { defaultOutput().map { delay(of: $0, scope: kAudioDevicePropertyScopeOutput) } ?? 0 }

    /// Seconds that a sound is on its way through a device.
    static func delay(of id: AudioObjectID, scope: AudioObjectPropertyScope) -> TimeInterval {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr, rate > 0 else { return 0 }
        let frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize]
            .reduce(0.0) { $0 + Double(uint32(id, $1, scope: scope) ?? 0) }
        return min(0.5, frames / rate)
    }

    /// Whether all its channels come in one piece. A device that is made of several others has more.
    static func hasOneOutputStream(_ id: AudioObjectID) -> Bool {
        objects(kAudioDevicePropertyStreams, of: id, scope: kAudioDevicePropertyScopeOutput).count == 1
    }

    private static func hasOutputStreams(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    /// The channels a stereo sound belongs to, counted from 0. An interface for a studio can have its speakers anywhere.
    static func stereoChannels(of id: AudioObjectID) -> (Int, Int) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelsForStereo, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var pair: (UInt32, UInt32) = (1, 2), size = UInt32(MemoryLayout<(UInt32, UInt32)>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &pair) == noErr, pair.0 > 0, pair.1 > 0 else { return (0, 1) }
        return (Int(pair.0) - 1, Int(pair.1) - 1)
    }

    static func uid(of id: AudioObjectID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

    /// One that Lilt made to read a tap. No other app sees it.
    private static func isOwn(_ id: AudioObjectID) -> Bool {
        if #available(macOS 14.2, *) { uid(of: id)?.hasPrefix(SoundTapDevice.prefix) == true } else { false }
    }

    @discardableResult
    static func set(_ value: UInt32, for selector: AudioObjectPropertySelector, of id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = value
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    /// Closes every input of a device but the last for what `reader` does there.
    static func readOnlyLastInput(of id: AudioObjectID, by reader: AudioDeviceIOProcID) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyIOProcStreamUsage, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        let count = objects(kAudioDevicePropertyStreams, of: id, scope: kAudioDevicePropertyScopeInput).count
        guard count > 1, let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else { return }
        let size = flags + count * MemoryLayout<UInt32>.size
        withUnsafeTemporaryAllocation(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment) { buffer in
            let usage = buffer.baseAddress!
            usage.storeBytes(of: unsafeBitCast(reader, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
            usage.storeBytes(of: UInt32(count), toByteOffset: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!, as: UInt32.self)
            for index in 0..<count { usage.storeBytes(of: index == count - 1 ? 1 : 0, toByteOffset: flags + index * MemoryLayout<UInt32>.size, as: UInt32.self) }
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(size), usage)
        }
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
