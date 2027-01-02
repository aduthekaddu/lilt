import Accelerate
import CoreAudio
import LiltCore
import os

/// Makes one app quieter than the others: a tap takes its sound off the speakers, and Lilt plays it there again, as loud
/// as the user wants it.
@available(macOS 14.2, *)
final class TapHands: MixerHands, @unchecked Sendable {
    /// As many samples at a time as Core Audio gives by itself. More would put the sound further behind the picture.
    private static let frames: UInt32 = 512
    /// How long one waits for the first sound of an app that plays, and how often it looks.
    private static let patience = 30, pause = DispatchTimeInterval.milliseconds(50)
    /// A slider that is dragged over its end comes back. Taking the tap down and up would be heard as a gap each time.
    private static let lingers = DispatchTimeInterval.milliseconds(600)
    /// An app has followed to another output by then, or it does not.
    private static let follows = DispatchTimeInterval.milliseconds(1500)

    /// Everything that waits for Core Audio, and the apps, belong to this queue.
    private let queue = DispatchQueue(label: "dev.lilt.mixer", qos: .userInitiated)
    private var apps: [String: TurnedDownApp] = [:]
    private var plans: [String: VolumePlan] = [:]
    private var outputListener: AudioObjectPropertyListenerBlock?
    /// The output of the Mac, as last heard of.
    private var macOutput: AudioObjectID?
    /// The gains by app, for whoever asks how loud one is without waiting for the queue.
    private let gains = OSAllocatedUnfairLock<[String: Gain]>(initialState: [:])

    func listen(to processes: [UInt32], answer: @escaping @MainActor (Bool) -> Void) {
        queue.async { [self] in
            let tail = SoundTail()
            let device = SoundTap(.these(processes), silences: false).flatMap { SoundTapDevice(reading: $0, frames: Self.frames) { tapped, _ in tail.append(tapped) } }
            guard let device, device.start() else { return reply(false, answer) }
            look(at: tail, of: device, times: Self.patience, answer)
        }
    }

    private func look(at tail: SoundTail, of device: SoundTapDevice, times: Int, _ answer: @escaping @MainActor (Bool) -> Void) {
        if tail.hasHeard || times == 0 { return reply(tail.hasHeard, answer) }
        queue.asyncAfter(deadline: .now() + Self.pause) { self.look(at: tail, of: device, times: times - 1, answer) }
    }

    private func reply(_ heard: Bool, _ answer: @escaping @MainActor (Bool) -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { answer(heard) } }
    }

    func follow(_ plans: [String: VolumePlan]) {
        queue.async { [self] in
            guard plans != self.plans else { return }
            self.plans = plans
            for (id, plan) in plans {
                // A tap keeps the programs it was made for, so when another helper of the app plays it gets a new one.
                if let app = apps[id], app.processes == plan.processes, app.follow(plan) { continue }
                // Rather too loud than gone: an app that Lilt cannot play in its place is let go.
                let app = TurnedDownApp(plan, frames: Self.frames)
                gains.withLock { $0[id] = app?.gain }
                apps[id] = app
            }
            listenToOutput(!plans.isEmpty)
            for (id, app) in apps where plans[id] == nil {
                // What was muted has nothing to play, and is to be heard at once.
                guard app.isRunning else { letGo(id); continue }
                app.gain.target = 1
                queue.asyncAfter(deadline: .now() + Self.lingers) { [self] in
                    guard self.plans[id] == nil, apps[id] === app else { return }
                    app.giveBack()
                    letGo(id)
                }
            }
        }
    }

    private func listenToOutput(_ listens: Bool) {
        var address = AudioDevices.defaultOutputAddress
        if listens, outputListener == nil {
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                let before = macOutput
                macOutput = AudioDevices.defaultOutput()
                apps.values.forEach { $0.outputChanges(from: before) }
                queue.asyncAfter(deadline: .now() + Self.follows) { [weak self] in self?.apps.values.forEach { $0.outputStays() } }
            }
            outputListener = listener
            macOutput = AudioDevices.defaultOutput()
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        } else if !listens, let listener = outputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
            outputListener = nil
        }
    }

    private func letGo(_ id: String) {
        gains.withLock { $0[id] = nil }
        apps[id] = nil
    }

    func peak(of app: String) -> Float { gains.withLock { $0[app] }?.takePeak() ?? 0 }
}

/// An app that Lilt plays in its place.
@available(macOS 14.2, *)
private final class TurnedDownApp {
    let processes: [UInt32]
    let gain = Gain()
    /// Keeps the app off every speaker while Lilt does not play it: when it is muted or paused, and while the output
    /// changes. At other times the player's own tap does. Two that silence one app at once can leave small holes in its
    /// sound. A device has to hold the tap for that. It never runs.
    private let silencer: SoundTap, holder: SoundTapDevice
    private let frames: UInt32
    private var player: SoundTapDevice?
    private var output: AudioObjectID?
    private(set) var isRunning = false

    init?(_ plan: VolumePlan, frames: UInt32) {
        // What plays is heard until Lilt plays it. What does not is silenced before it can begin at full volume.
        guard let silencer = SoundTap(.these(plan.processes), silences: !Self.isHeard(plan)),
              let holder = SoundTapDevice(reading: silencer, frames: frames, work: { _, _ in }) else { return nil }
        self.silencer = silencer
        self.holder = holder
        self.frames = frames
        processes = plan.processes
        guard follow(plan) else { return nil }
    }

    /// What is muted or plays nothing needs nobody to play it.
    private static func isHeard(_ plan: VolumePlan) -> Bool { plan.isPlaying && plan.gain > 0 }

    /// False when it cannot be played. Its sound is gone for as long as the taps are there.
    func follow(_ plan: VolumePlan) -> Bool {
        let wanted = plan.device ?? AudioDevices.defaultOutput()
        if let player, !Self.isHeard(plan) || wanted != output {
            guard silencer.setSilences(true) else { return false }
            if isRunning {
                gain.fadeOut()
                player.pause()
            }
            isRunning = false
            if wanted != output { self.player = nil }
        }
        guard Self.isHeard(plan) else { return silencer.setSilences(true) }
        if isRunning {
            gain.target = plan.gain
            return true
        }
        guard let wanted else { return false }
        // A player silences the app as soon as it is made, and its first sound comes a tenth of a second later. That would
        // be missing from a song that is heard now. So another one, which silences nothing, plays meanwhile.
        let meanwhile = Gain(), bridge = silencer.silences ? nil : makePlayer(on: wanted, with: meanwhile, silences: false)
        if let bridge, bridge.start(), meanwhile.hasBegun() { meanwhile.target = plan.gain }
        guard let player = player ?? makePlayer(on: wanted, with: gain, silences: true) else { return false }
        self.player = player
        output = wanted
        gain.target = 0
        isRunning = player.start() && gain.hasBegun()
        gain.target = plan.gain
        if bridge != nil { meanwhile.fadeOut() }
        return isRunning && silencer.setSilences(false)
    }

    /// The app is heard by itself again. The player has to be gone for that, which takes as long as its start, and so
    /// the other one plays meanwhile here too.
    func giveBack() {
        let meanwhile = Gain(), bridge = output.flatMap { makePlayer(on: $0, with: meanwhile, silences: false) }
        if let bridge, bridge.start(), meanwhile.hasBegun() { meanwhile.target = 1 }
        gain.fadeOut()
        meanwhile.target = 0
        // It silences too if the output has just changed.
        _ = silencer.setSilences(false)
        player = nil
        withExtendedLifetime(bridge) { meanwhile.fadeOut() }
    }

    private func makePlayer(on device: AudioObjectID, with gain: Gain, silences: Bool) -> SoundTapDevice? {
        guard let uid = AudioDevices.uid(of: device) else { return nil }
        gain.channels = AudioDevices.stereoChannels(of: device)
        let tap = (AudioDevices.hasOneOutputStream(device) ? SoundTap(.playing(processes, on: uid), silences: silences) : nil) ?? SoundTap(.these(processes), silences: silences)
        return tap.flatMap { SoundTapDevice(reading: $0, output: uid, frames: frames) { gain.render($0, $1) } }
    }

    /// The Mac plays through another device from now on, and the app follows in a moment. The player's tap knows only the
    /// old one, so the app would be loud on the new one until Lilt plays it there. An app on a device of its own stays.
    func outputChanges(from device: AudioObjectID?) {
        if output == nil || output == device { _ = silencer.setSilences(true) }
    }

    /// It did not follow, as it plays on a device of its own choice.
    func outputStays() {
        if isRunning { _ = silencer.setSilences(false) }
    }
}

/// Plays a sound quieter, on Core Audio's own thread.
final class Gain: @unchecked Sendable {
    /// The whole way from silent to full takes as long as 10 ms at 48 kHz. Quicker would click.
    private static let step: Float = 1 / 480

    private let lock = OSAllocatedUnfairLock()
    private var wanted: Float = 0
    private var loudest: Float = 0
    /// How often Core Audio asked for the sound, and how often there was one.
    private var calls = 0, sounds = 0
    private var pair = (0, 1)
    /// What the last sample was played with. Only Core Audio's thread has it.
    private var current: Float = 0

    var target: Float {
        get { lock.withLock { wanted } }
        set { lock.withLock { wanted = newValue } }
    }

    /// The left and the right channel of the output, counted from 0. It is the same for mono.
    var channels: (Int, Int) {
        get { lock.withLock { pair } }
        set { lock.withLock { pair = newValue } }
    }

    /// Waits for the first sound, which comes a tenth of a second after the start of a device. Silence may be all there is.
    func hasBegun() -> Bool {
        let before = lock.withLock { (calls, sounds) }
        for _ in 0..<60 {
            if lock.withLock({ sounds }) > before.1 { return true }
            usleep(5_000)
        }
        return lock.withLock { calls } > before.0
    }

    /// Waits until the last of it is played, as a sound that is cut off clicks.
    func fadeOut() {
        target = 0
        usleep(30_000)
    }

    func takePeak() -> Float {
        lock.lock()
        defer {
            loudest = 0
            lock.unlock()
        }
        return loudest
    }

    func render(_ tapped: UnsafeMutableAudioBufferListPointer, _ played: UnsafeMutableAudioBufferListPointer) {
        for buffer in played { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
        // The tap is the last input. Those before it belong to the output device.
        guard let input = tapped.last, let source = input.mData?.assumingMemoryBound(to: Float.self), input.mNumberChannels > 0 else { return }
        let from = Int(input.mNumberChannels), frames = Int(input.mDataByteSize) / MemoryLayout<Float>.size / from
        var peak: Float = 0
        vDSP_maxmgv(source, 1, &peak, vDSP_Length(frames * from))
        lock.lock()
        loudest = max(loudest, peak)
        calls += 1
        if peak > 0 { sounds += 1 }
        let target = wanted, pair = self.pair
        lock.unlock()
        let start = current
        // The sound of one device has the channels of that device.
        if played.count == 1, let data = played[0].mData?.assumingMemoryBound(to: Float.self), Int(played[0].mNumberChannels) == from {
            var gain = start
            for frame in 0..<min(frames, Int(played[0].mDataByteSize) / MemoryLayout<Float>.size / from) {
                gain += min(Self.step, max(-Self.step, target - gain))
                for channel in frame * from..<(frame + 1) * from { data[channel] = source[channel] * gain }
            }
            current = gain
            return
        }
        // One speaker plays both sides.
        let isMono = pair.0 == pair.1 || Self.channel(pair.1, of: played) == nil
        var end = start
        for (channel, side) in [(pair.0, 0), (pair.1, 1)] {
            guard let (data, stride, room) = Self.channel(channel, of: played) else { continue }
            var gain = start
            for frame in 0..<min(frames, room) {
                gain += min(Self.step, max(-Self.step, target - gain))
                let left = source[frame * from], right = from > 1 ? source[frame * from + 1] : left
                data[frame * stride] = (isMono ? (left + right) / 2 : side == 0 ? left : right) * gain
            }
            end = gain
        }
        current = end
    }

    /// Where a channel lies. A device has all of them in one buffer, or a buffer for each, or some of both.
    private static func channel(_ channel: Int, of buffers: UnsafeMutableAudioBufferListPointer) -> (UnsafeMutablePointer<Float>, stride: Int, frames: Int)? {
        var first = 0
        for buffer in buffers {
            let count = Int(buffer.mNumberChannels)
            if channel < first + count, let data = buffer.mData?.assumingMemoryBound(to: Float.self) {
                return (data + (channel - first), count, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / count)
            }
            first += count
        }
        return nil
    }
}
