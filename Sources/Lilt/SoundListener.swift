import AppKit
import CoreAudio
import LiltCore

/// Whether macOS lets Lilt hear other apps. There is no call that tells: without the leave all is silent. So Lilt knows
/// it has the leave once it heard something.
@MainActor @Observable
final class SoundLeave {
    enum State { case unknown, given, missing }

    private(set) var state = State.unknown

    init(_ state: State = .unknown) { self.state = state }

    func heard(_ something: Bool) {
        // A silence after something was heard is only a silence.
        let next = something ? State.given : state == .given ? .given : .missing
        if next != state { state = next }
    }

    /// Where the user gives it.
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
    }
}

/// Something that moves with the sound.
@MainActor
protocol SoundFollower: AnyObject {
    /// It may be time to start moving again: the silence is over.
    func soundChanged()
}

/// What brings the sound of a player to a `SoundTail`. Tests give their own.
protocol SoundEar: AnyObject {
    /// Takes the place of what was open before. `opened` is called once macOS let it start, which the first time takes
    /// until the user has answered, and again when the output changes: with the samples in a second and the
    /// seconds until they are heard. Nil when it could not start.
    func open(_ player: String?, into tail: SoundTail, opened: @escaping @MainActor ((rate: Double, delay: TimeInterval)?) -> Void)
    func close()
}

/// Hears what plays, so that the bars can move with it.
///
/// It listens only while some bars that can be seen want it, and for a moment longer, as the bars of one page go and
/// those of the next come. Nothing of the sound is kept but its last second, in memory.
@MainActor
final class SoundListener {
    private enum Phase: Equatable {
        case closed
        /// Waiting for the first sound. `since` is when it began to listen, nil while macOS asks the user.
        case opening(since: TimeInterval?)
        case hearing
        /// Something plays and nothing is heard: macOS has no leave for Lilt, or the sound goes another way.
        case deaf(since: TimeInterval)
    }

    private struct Follower {
        weak var view: SoundFollower?
        var player: String?
    }

    /// How long it goes on without anybody, how long nothing may be heard before the bars move by themselves, and how
    /// long it keeps trying then.
    static let lingers = 0.25, patience = 1.5, tries = 10.0
    /// What a picture takes to the screen, and how far the middle of what the spectrum looks at lies back.
    private static let ownDelay = 0.016 + Double(SoundSpectrum.length) / 48_000 / 2

    private let ear: SoundEar
    private let leave: SoundLeave
    private let now: () -> TimeInterval
    private var phase = Phase.closed
    private var followers: [ObjectIdentifier: Follower] = [:]
    private var player: String?
    private var closing: DispatchWorkItem?
    private var tail = SoundTail()
    private var spectrum: (rate: Double, spectrum: SoundSpectrum)?
    private var delay = 0
    private var samples = [Float](repeating: 0, count: SoundSpectrum.length)
    private var bars = SoundBars()
    private var drawn: TimeInterval?
    private var wake: DispatchSourceUserDataAdd?
    /// Nothing sounds and the bars are at rest. Nobody needs to draw until `soundChanged`.
    private(set) var isQuiet = false
    var isDeaf: Bool { if case .deaf = phase { true } else { false } }
    var isListening: Bool { phase != .closed }

    init(ear: SoundEar, leave: SoundLeave, now: @escaping () -> TimeInterval = CACurrentMediaTime) {
        self.ear = ear
        self.leave = leave
        self.now = now
    }

    /// Nil on a macOS that lets nobody hear other apps.
    static func make(_ leave: SoundLeave) -> SoundListener? {
        if #available(macOS 14.2, *) { SoundListener(ear: TapEar(), leave: leave) } else { nil }
    }

    func join(_ follower: SoundFollower, player: String?) {
        followers[ObjectIdentifier(follower)] = Follower(view: follower, player: player)
        closing?.cancel()
        closing = nil
        if phase == .closed || player != self.player { open(player) }
    }

    func leave(_ follower: ObjectIdentifier) {
        guard followers.removeValue(forKey: follower) != nil, followers.isEmpty, phase != .closed else { return }
        close(after: Self.lingers)
    }

    /// Listens for a moment to whatever plays, so that macOS asks the user when they chose this and not in the middle
    /// of a song. Where bars listen in vain it begins again, as the user may have allowed it since.
    func ask() {
        guard leave.state != .given, phase == .closed || isDeaf else { return }
        open(player)
    }

    /// Another try where it gave up, as the user may have allowed it since.
    func songChanged() {
        if phase == .deaf(since: .infinity) { open(player) }
    }

    private func close(after wait: TimeInterval) {
        closing?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close() } }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func open(_ player: String?) {
        self.player = player
        let tail = SoundTail()
        self.tail = tail
        setQuiet(false)
        drawn = nil
        phase = .opening(since: nil)
        ear.open(player, into: tail) { [weak self] format in
            guard let self, self.tail === tail else { return }
            // Nobody draws, so nobody would look whether something was heard.
            if self.followers.isEmpty { self.close(after: 1) }
            guard let format else {
                self.leave.heard(false)
                self.phase = .deaf(since: self.now())
                return
            }
            if self.spectrum?.rate != format.rate { self.spectrum = (format.rate, SoundSpectrum(rate: format.rate)) }
            self.delay = Int(max(0, format.delay - Self.ownDelay) * format.rate)
            if self.phase == .opening(since: nil) { self.phase = .opening(since: self.now()) }
        }
    }

    private func close() {
        closing = nil
        look(at: now())
        ear.close()
        tail = SoundTail()
        bars = SoundBars()
        setQuiet(false)
        phase = .closed
    }

    /// How tall the bars are at media time `time`, each from 0 at rest to 1. Nil while nothing can be heard, and the bars
    /// have to move by themselves.
    func heights(at time: TimeInterval) -> SIMD4<Float>? {
        look(at: time)
        switch phase {
        case .closed, .deaf: return nil
        // It is a tenth of a second until the music is there. The bars wait for it where they are.
        case .opening: return leave.state == .given ? .zero : nil
        case .hearing: break
        }
        // The bars of two pages can show at once.
        let passed = time - (drawn ?? time - 1 / 30)
        guard passed > 0.004, let spectrum = spectrum?.spectrum else { return bars.heights }
        drawn = time
        let isThere = samples.withUnsafeMutableBufferPointer { tail.copy(SoundSpectrum.length, before: delay, to: $0.baseAddress!) }
        bars.step(isThere ? samples.withUnsafeBufferPointer { spectrum.bands(of: $0.baseAddress!) } : .silent, after: passed)
        // Until the next sound there is nothing to draw. A long quiet note lets the bars rest as well, but it is no
        // silence, and what is on its way to the headphones is still to come.
        if bars.isAtRest, isThere, tail.isSilent(for: delay + SoundSpectrum.length) { setQuiet(true) }
        return bars.heights
    }

    private func look(at time: TimeInterval) {
        switch phase {
        case .opening, .deaf:
            if tail.hasHeard {
                leave.heard(true)
                phase = .hearing
            } else if case .opening(let since?) = phase, time - since > Self.patience {
                leave.heard(false)
                phase = leave.state == .given ? .hearing : .deaf(since: time)
            } else if case .deaf(let since) = phase, time - since > Self.tries {
                // Enough. The next song (`songChanged`), or the next look at the bars, is another try.
                ear.close()
                phase = .deaf(since: .infinity)
            }
        case .closed, .hearing: break
        }
    }

    private func setQuiet(_ quiet: Bool) {
        guard quiet != isQuiet else { return }
        isQuiet = quiet
        wake?.cancel()
        wake = nil
        tail.callOnce(nil)
        if quiet {
            let source = DispatchSource.makeUserDataAddSource(queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    if let self, self.isQuiet { self.setQuiet(false) }
                }
            }
            source.activate()
            wake = source
            tail.callOnce(source)
        } else {
            followers.values.forEach { $0.view?.soundChanged() }
        }
    }
}

/// Hears a player through a tap on its programs, or on the whole Mac where those cannot be told.
@available(macOS 14.2, *)
final class TapEar: SoundEar, @unchecked Sendable {
    /// Twice the usual number, so that Core Audio calls half as often: every 21 ms.
    private static let frames: UInt32 = 1024

    /// Everything that waits for Core Audio, and the devices, belong to this queue.
    private let queue = DispatchQueue(label: "dev.lilt.sound-ear", qos: .userInitiated)
    private var device: SoundTapDevice?
    private var programs: [AudioObjectID]?
    /// Counts what was asked for, so that what is out of date is left undone. On the main thread.
    private var turn = 0
    private var watch: SoundProcessWatch?

    func open(_ player: String?, into tail: SoundTail, opened: @escaping @MainActor ((rate: Double, delay: TimeInterval)?) -> Void) {
        close()
        let turn = turn
        // A browser opens its sound in a program that may not be there yet, or comes anew.
        let watch = SoundProcessWatch { [weak self] processes in
            guard let self, self.turn == turn else { return }
            self.queue.async { self.follow(AudioDevices.programs(of: player, among: processes), into: tail, opened: opened) }
        }
        self.watch = watch
        watch.start()
    }

    func close() {
        turn += 1
        watch?.stop()
        watch = nil
        queue.async { [self] in
            device = nil
            programs = nil
        }
    }

    private func follow(_ wanted: [AudioObjectID], into tail: SoundTail, opened: @escaping @MainActor ((rate: Double, delay: TimeInterval)?) -> Void) {
        var rate = 48_000.0
        if device == nil || wanted != programs {
            device = nil
            programs = wanted
            guard let tap = SoundTap(wanted.isEmpty ? .all(but: AudioDevices.ownProcess.map { [$0] } ?? []) : .these(wanted), silences: false),
                  let device = SoundTapDevice(reading: tap, frames: Self.frames, work: { tapped, _ in tail.append(tapped) }), device.start()
            else { return DispatchQueue.main.async { MainActor.assumeIsolated { opened(nil) } } }
            self.device = device
            rate = tap.rate ?? rate
        } else {
            rate = device?.rate ?? rate
        }
        // What the tap needs is over already when Lilt gets the sound.
        let format = (rate: rate, delay: max(0, AudioDevices.outputDelay() - (device?.age ?? 0)))
        DispatchQueue.main.async { MainActor.assumeIsolated { opened(format) } }
    }
}
