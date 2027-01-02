import AppKit
import CoreAudio
import LiltCore
import Observation

/// What does to the sound of the apps what the mixer says. Tests give their own.
protocol MixerHands: AnyObject {
    /// Listens to these programs for a moment, and says whether it heard anything. The first time macOS asks the user
    /// meanwhile, and the answer comes after theirs.
    func listen(to processes: [UInt32], answer: @escaping @MainActor (Bool) -> Void)
    /// From now on each app sounds as its plan says, and every other one as it did without Lilt.
    func follow(_ plans: [String: VolumePlan])
    /// How loud an app in a plan was since the last time somebody asked, from 0 to 1, before it was turned down.
    func peak(of app: String) -> Float
}

/// Where the sound goes now, and how loud the whole Mac is.
struct MixerOutput: Equatable {
    var name: String
    var symbol: String
    /// Nil for a device that has no volume, such as most displays.
    var level: Double?
    var isMuted = false
}

/// The mixer: which apps play, how loud each of them is, and where the sound goes.
///
/// It looks at the programs only while its page shows or an app is turned down, and Core Audio tells it when something
/// changes. At rest it costs nothing.
@MainActor @Observable
final class MixerDesk {
    private(set) var ledger = MixerLedger()
    private(set) var output: MixerOutput?
    /// The programs of this moment are known, so that a page without any says so at once and not a moment too early.
    private(set) var hasLooked = false
    /// Waiting for the user's answer to macOS, or for the first sound after it.
    private(set) var isAsking = false
    @ObservationIgnored private let hands: MixerHands?
    @ObservationIgnored private let leave: SoundLeave
    @ObservationIgnored private let runs: (String) -> Bool
    @ObservationIgnored private let looks: Bool
    @ObservationIgnored private var isOn = false
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private var programs: SoundProcessWatch?
    @ObservationIgnored private var volume: OutputWatch?
    /// The programs of the last look, and what calls when an app quits.
    @ObservationIgnored private var last: [SoundProcess] = []
    @ObservationIgnored private var quits: NSObjectProtocol?

    /// Without `hands` nothing can be turned down, as before macOS 14.2. A test says itself what plays and turns `looks` off.
    init(hands: MixerHands?, leave: SoundLeave, runs: @escaping (String) -> Bool = MixerDesk.isRunning, looks: Bool = true) {
        self.hands = hands
        self.leave = leave
        self.runs = runs
        self.looks = looks
    }

    static func make(_ leave: SoundLeave) -> MixerDesk {
        if #available(macOS 14.2, *) { MixerDesk(hands: TapHands(), leave: leave) } else { MixerDesk(hands: nil, leave: leave) }
    }

    var canMix: Bool { hands != nil }

    // MARK: - On and off

    func start() {
        isOn = true
        keepUp()
    }

    /// Every app is as loud again as it was without Lilt.
    func stop() {
        isOn = false
        ledger = MixerLedger()
        (hasLooked, isAsking) = (false, false)
        keepUp()
    }

    func setWatching(_ watching: Bool) {
        guard watching != isWatching else { return }
        isWatching = watching
        if !watching {
            ledger.closed()
            hasLooked = ledger.isNeeded
        }
        keepUp()
    }

    /// Starts and stops what listens, and passes on what is to be done.
    private func keepUp() {
        let needsPrograms = looks && isOn && hands != nil && (isWatching || ledger.isNeeded), needsOutput = looks && isOn && isWatching
        if needsPrograms, programs == nil {
            let watch = SoundProcessWatch { [weak self] in self?.took($0) }
            programs = watch
            watch.start()
            // Core Audio tells first that the sound of an app is closed, and macOS a moment later that the app is gone.
            quits = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appQuit() }
            }
        } else if !needsPrograms, let watch = programs {
            watch.stop()
            programs = nil
            if let quits { NSWorkspace.shared.notificationCenter.removeObserver(quits) }
            quits = nil
        }
        if needsOutput, volume == nil {
            let watch = OutputWatch { [weak self] in
                if let self, self.volume != nil, self.output != $0 { self.output = $0 }
            }
            volume = watch
            watch.start()
        } else if !needsOutput, let watch = volume {
            watch.stop()
            volume = nil
        }
        if let question = ledger.question, !isAsking {
            if leave.state == .given { return answered(true) }
            isAsking = true
            hands?.listen(to: question) { [weak self] heard in
                guard let self, self.isAsking else { return }
                self.isAsking = false
                self.answered(heard)
            }
        }
        hands?.follow(ledger.plans)
    }

    private func answered(_ heard: Bool) {
        leave.heard(heard)
        // The app may have stopped in the middle of the question. Then silence is no answer.
        if heard || ledger.question != nil { ledger.heard(heard) }
        keepUp()
    }

    /// Where the sound goes, for a picture of the page.
    func show(_ output: MixerOutput) { self.output = output }

    /// The programs that have the sound open now.
    func took(_ processes: [SoundProcess]) {
        last = processes
        guard isOn, isWatching || ledger.isNeeded else { return }
        var next = ledger
        next.took(processes, isRunning: runs)
        if !isWatching { next.closed() }
        if next != ledger { ledger = next }
        if !hasLooked { hasLooked = true }
        keepUp()
    }

    /// The volume of an app goes with it. Opened again, it is as loud as ever.
    func appQuit() { took(last) }

    nonisolated static func isRunning(_ app: String) -> Bool {
        guard let id = Bundle(path: app)?.bundleIdentifier else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    // MARK: - What the user does

    func setVolume(_ volume: Double, of app: String) {
        ledger.setVolume(volume, of: app)
        keepUp()
    }

    func toggleMute(of app: String) {
        ledger.toggleMute(of: app)
        keepUp()
    }

    func setOutputLevel(_ level: Double) {
        output?.level = level
        output?.isMuted = false
        volume?.set(level)
    }

    func toggleOutputMute() {
        guard let muted = output?.isMuted else { return }
        output?.isMuted = !muted
        volume?.setMuted(!muted)
    }

    func peak(of app: String) -> Float { hands?.peak(of: app) ?? 0 }
}

/// Keeps the mixer among the island's pages. It never shows in the closed island.
@MainActor
final class MixerSource: ActivitySource {
    private let desk: MixerDesk
    private var host: ActivityHost?

    init(desk: MixerDesk) { self.desk = desk }

    func start(_ host: ActivityHost) {
        self.host = host
        desk.start()
        // Older than any other but the vitals, so the two are the last pages before Home.
        host.upsert(Activity(id: IslandModel.mixerID, source: "mixer", priority: .background, content: .mixer, startedAt: .distantPast + 1))
    }

    func stop() {
        desk.stop()
        host?.end(IslandModel.mixerID)
        host = nil
    }
}

/// Tells how loud the Mac is and through what it plays, when either changes.
final class OutputWatch: @unchecked Sendable {
    /// Everything below belongs to this queue, as each look waits for Core Audio.
    private let queue = DispatchQueue(label: "dev.lilt.mixer-output", qos: .userInitiated)
    private let onChange: @MainActor (MixerOutput?) -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private var device: OutputDevice?
    private var listened: [(AudioObjectID, AudioObjectPropertyAddress)] = []

    /// `onChange` is called with the output of now after `start`, and again whenever it changes.
    init(onChange: @escaping @MainActor (MixerOutput?) -> Void) {
        self.onChange = onChange
    }

    func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            listener = { [weak self] _, _ in self?.look() }
            look()
        }
    }

    func stop() {
        queue.async { [self] in
            listen(to: [])
            listener = nil
            device = nil
        }
    }

    func set(_ level: Double) {
        queue.async { [self] in
            guard let device else { return }
            if device.mute() == true { _ = device.setMute(false) }
            device.volumeElements().forEach { _ = device.setScalar($0, Float(level)) }
        }
    }

    func setMuted(_ muted: Bool) {
        queue.async { [self] in _ = device?.setMute(muted) }
    }

    private func look() {
        guard listener != nil else { return }
        let found = OutputDevice.defaultOutput()
        if found?.id != device?.id || listened.isEmpty {
            device = found
            var wanted = [(AudioObjectID(kAudioObjectSystemObject), AudioDevices.defaultOutputAddress)]
            if let found {
                for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
                    for element in [kAudioObjectPropertyElementMain] + OutputDevice.channels where found.has(selector, element) {
                        wanted.append((found.id, AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)))
                    }
                }
            }
            listen(to: wanted)
        }
        let output = found.flatMap { found in
            AudioDevices.device(found.id).map { device in
                MixerOutput(name: device.name, symbol: AudioOutputChange.symbol(transport: device.transport, name: device.name),
                            level: found.volumeElements().isEmpty ? nil : found.volume().map(Double.init), isMuted: found.mute() ?? false)
            }
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onChange(output) }
        }
    }

    private func listen(to wanted: [(AudioObjectID, AudioObjectPropertyAddress)]) {
        guard let listener else { return }
        for (object, address) in listened {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, listener)
        }
        for (object, address) in wanted {
            var address = address
            AudioObjectAddPropertyListenerBlock(object, &address, queue, listener)
        }
        listened = wanted
    }
}
