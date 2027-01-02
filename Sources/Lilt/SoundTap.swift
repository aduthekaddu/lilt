import Accelerate
import AudioToolbox
import CoreAudio
import LiltCore
import os

/// The sound of some programs, or of the whole Mac, before it reaches the speakers: a Core Audio process tap.
///
/// A tap belongs to the process that made it. When Lilt ends, however it ends, macOS takes its taps down, and what they
/// silenced is heard again.
@available(macOS 14.2, *)
final class SoundTap {
    enum Programs {
        /// Core Audio's numbers of them.
        case these([AudioObjectID])
        case all(but: [AudioObjectID])
        /// Only what they play on one device, in all of its channels. Core Audio has it in its hands much sooner than the
        /// mix of everything they play: 22 ms instead of 87 until it is heard again.
        case playing([AudioObjectID], on: String)
    }

    private let id: AudioObjectID
    private let description: CATapDescription
    fileprivate var uuid: UUID { description.uuid }

    /// `silences` keeps the programs off the speakers from the moment a `SoundTapDevice` holds the tap until the tap is
    /// gone, whether or not anybody reads it. That works without the user's leave too.
    init?(_ programs: Programs, silences: Bool) {
        let description = switch programs {
        case .these(let ids): CATapDescription(stereoMixdownOfProcesses: ids)
        case .all(let ids): CATapDescription(stereoGlobalTapButExcludeProcesses: ids)
        case .playing(let ids, let device): CATapDescription(processes: ids, deviceUID: device, stream: 0)
        }
        description.name = "Lilt"
        description.isPrivate = true
        description.muteBehavior = silences ? .muted : .unmuted
        self.description = description
        var made = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &made) == noErr, made != kAudioObjectUnknown else { return nil }
        id = made
    }

    deinit { AudioHardwareDestroyProcessTap(id) }

    /// Whether the programs are kept off the speakers. Whoever reads the tap misses 22 ms when this changes.
    var silences: Bool { description.muteBehavior == .muted }

    func setSilences(_ silences: Bool) -> Bool {
        guard silences != self.silences else { return true }
        description.muteBehavior = silences ? .muted : .unmuted
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var description = description
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), &description) == noErr
    }

    /// How many samples a second it gives.
    var rate: Double? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 else { return nil }
        return format.mSampleRate
    }
}

/// Reads a tap, and can play something else in its place. Core Audio gives a tap's sound only through a device that
/// holds it, so this makes one that no other app sees.
///
/// Its `work` runs on Core Audio's own thread for every few milliseconds of sound. It must not wait for anything there.
@available(macOS 14.2, *)
final class SoundTapDevice {
    typealias Work = (_ tapped: UnsafeMutableAudioBufferListPointer, _ played: UnsafeMutableAudioBufferListPointer) -> Void

    /// How the names of these devices begin, so that no list of outputs offers them.
    static let prefix = "dev.lilt.tap."

    private let tap: SoundTap
    var rate: Double? { tap.rate }
    /// Seconds from a sound in the tap until `work` gets it.
    var age: TimeInterval { AudioDevices.delay(of: id, scope: kAudioDevicePropertyScopeInput) }
    private var id = AudioObjectID(kAudioObjectUnknown)
    private var reader: AudioDeviceIOProcID?

    /// `output` is the device to play on. Without one nothing can be played, and nothing else of the Mac is touched.
    init?(reading tap: SoundTap, output: String? = nil, frames: UInt32, work: @escaping Work) {
        self.tap = tap
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lilt", kAudioAggregateDeviceUIDKey: Self.prefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        if let output {
            description[kAudioAggregateDeviceMainSubDeviceKey] = output
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
        }
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        AudioDevices.set(frames, for: kAudioDevicePropertyBufferFrameSize, of: id)
        let result = AudioDeviceCreateIOProcIDWithBlock(&reader, id, nil) { _, tapped, _, played, _ in
            work(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: tapped)), UnsafeMutableAudioBufferListPointer(played))
        }
        guard result == noErr, let reader else { return nil }
        // A headset has a microphone of its own. It stays closed: nobody wants to hear it, and wireless headphones
        // would sound like a telephone.
        if output != nil { AudioDevices.readOnlyLastInput(of: id, by: reader) }
    }

    /// Waits. The first time macOS asks the user whether Lilt may hear other apps, and this returns when they have
    /// answered: never call it on the main thread. It succeeds without the leave too, and then all is silent.
    func start() -> Bool { AudioDeviceStart(id, reader) == noErr }

    func pause() { AudioDeviceStop(id, reader) }

    deinit {
        if let reader {
            AudioDeviceStop(id, reader)
            AudioDeviceDestroyIOProcID(id, reader)
        }
        if id != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(id) }
    }
}

/// The last second of a sound in one channel, written by Core Audio's thread and read by whoever draws it.
final class SoundTail: @unchecked Sendable {
    /// A power of two, more than a second at 48 kHz.
    private static let room = 1 << 16
    /// As loud as a fan in the next room. Below this nobody would say that something plays.
    private static let audible: Float = 0.001

    private let lock = OSAllocatedUnfairLock()
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: room)
    private var count = 0
    private var heard = false
    /// Where in the sound the last part was that somebody could hear.
    private var loud = 0
    /// Called once, when it is no longer silent. On Core Audio's thread.
    private var wake: DispatchSourceUserDataAdd?

    init() { samples.initialize(repeating: 0, count: Self.room) }

    deinit { samples.deallocate() }

    /// Adds the left and right channel of the newest sound.
    func append(_ buffers: UnsafeMutableAudioBufferListPointer) {
        guard let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = max(1, Int(buffer.mNumberChannels)), frames = min(Self.room, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels)
        guard frames > 0 else { return }
        var peak: Float = 0
        vDSP_maxmgv(data, 1, &peak, vDSP_Length(frames * channels))
        // The other side holds it for as long as it takes to copy a few thousand numbers.
        lock.lock()
        for index in 0..<frames {
            let left = data[index * channels], right = channels > 1 ? data[index * channels + 1] : left
            samples[(count + index) & (Self.room - 1)] = (left + right) / 2
        }
        count += frames
        if peak > 0 { heard = true }
        if peak > Self.audible { loud = count }
        let waker = peak > Self.audible ? wake : nil
        if waker != nil { wake = nil }
        lock.unlock()
        waker?.add(data: 1)
    }

    /// Whether there ever was anything but silence.
    var hasHeard: Bool { lock.withLock { heard } }

    /// Whether the last `length` samples were too quiet to be heard.
    func isSilent(for length: Int) -> Bool { lock.withLock { count - loud >= length } }

    /// Copies `length` samples that end `delay` samples ago. False until there are so many.
    func copy(_ length: Int, before delay: Int, to target: UnsafeMutablePointer<Float>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let start = count - delay - length
        guard start >= 0, delay + length <= Self.room else { return false }
        for index in 0..<length { target[index] = samples[(start + index) & (Self.room - 1)] }
        return true
    }

    func callOnce(_ source: DispatchSourceUserDataAdd?) { lock.withLock { wake = source } }
}
