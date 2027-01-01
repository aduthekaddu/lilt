import Foundation

/// What the user wants to see of the players on this Mac.
public struct NowPlayingRules: Equatable, Sendable {
    /// Bundle identifiers of apps whose tracks and videos never show.
    public var ignored: Set<String>
    /// How long a paused track stays, in seconds.
    public var pausedLinger: TimeInterval

    public static let pausedLingers: [TimeInterval] = [0, 20, 60, 300]

    public init(ignored: Set<String> = [], pausedLinger: TimeInterval = 20) {
        self.ignored = ignored
        self.pausedLinger = pausedLinger
    }

    public func ignores(_ content: NowPlayingContent) -> Bool { content.sourceBundleID.map(ignored.contains) ?? false }
}

/// Everything `NowPlayingSource` decides about the Now Playing activity and its helper's
/// timers, as a pure function of decoded messages and the time. The source performs the
/// returned actions: it owns the helper process, the real timers and the island host.
public struct NowPlayingSession: Equatable, Sendable {
    public enum Deadline: Hashable, Sendable, CaseIterable {
        /// The presence rule's deadline: a gap after "empty", or a paused player's linger.
        case presence
        /// A helper died; unless a restarted one reports the player in time, it goes.
        case stale
        /// Launch the helper again.
        case restart
        /// The helper was asked something and has said nothing since.
        case answer
    }

    /// Whether an update should make the island peek.
    public enum Peek: Equatable, Sendable {
        case none
        case always
        /// Only if the island no longer shows the activity (a resumed player that had been let go).
        case ifAbsent
    }

    public enum Input: Equatable, Sendable {
        case start
        case launched
        case launchFailed
        /// A state with a track, already decoded and sanitized.
        case state(NowPlayingContent)
        case empty
        case rules(NowPlayingRules)
        case helperDied
        /// The helper is not where it belongs.
        case helperMissing
        /// The helper said something of its own accord.
        case helperSpoke
        /// The helper answered the oldest question that waits for one.
        case helperAnswered
        /// macOS does not let the helper read what plays. It ends after saying so.
        case helperRefused
        /// The helper was asked something that it answers at once.
        case asked
        /// The user wants the helper started again, now.
        case restart
        /// A timer for this deadline went off. It may be early; the session decides. `playerSounds` says that the app
        /// of a paused track is still heard: a browser plays on in one tab when a video in another is paused.
        case timerFired(Deadline, playerSounds: Bool = false)
        case stop
    }

    public enum Action: Equatable, Sendable {
        case show(NowPlayingContent, peek: Peek)
        case end
        /// Replaces any timer already set for this deadline.
        case schedule(Deadline, at: Date)
        case cancel(Deadline)
        case launchHelper
        /// End a helper that no longer answers.
        case stopHelper
        /// Stop holding the previous cover while a new one loads (`ArtworkHold.endHold`).
        case endArtworkHold
    }

    public static let staleAfter: TimeInterval = 5
    /// A helper that worked and ran this long before dying earns a fast restart again.
    public static let healthyRun: TimeInterval = 30
    public static let maximumRestartDelay: TimeInterval = 60
    /// macOS seldom changes its mind, and asking it costs a new process each time.
    public static let refusedRestartDelay: TimeInterval = 15 * 60
    /// A helper that works answers within milliseconds, but a busy Mac can hold it up.
    public static let answerWithin: TimeInterval = 2
    /// The first answer of a new helper takes longer: macOS checks the program before it runs.
    public static let startWithin: TimeInterval = 15

    /// An empty player is quiet. While the helper restarts, music may still be playing.
    public enum Report: Equatable, Sendable {
        case unknown, restarting, empty
        case track(NowPlayingContent)

        /// An automatic ending can replace the chime only when the player is quiet.
        public var isQuiet: Bool {
            switch self {
            case .unknown, .restarting: false
            case .empty: true
            case .track(let content): !content.isPlaying
            }
        }
    }

    public private(set) var presence: NowPlayingPresence
    public private(set) var current: NowPlayingContent?
    /// The helper's last report includes players that the island hides.
    public private(set) var report = Report.unknown
    /// What the player said last, also when it does not show: an ignored app's track, or one that is paused for long.
    public var reported: NowPlayingContent? {
        if case .track(let content) = report { return content }
        return nil
    }
    public private(set) var rules = NowPlayingRules()
    /// What an ignored app plays. It shows if the user takes the app back.
    private var ignored: NowPlayingContent?
    public private(set) var deadlines: [Deadline: Date] = [:]
    public private(set) var isRunning = false
    /// The player reported no item and no state has arrived since: the empty-state grace period.
    public private(set) var reportedEmpty = false
    public private(set) var health = MediaBridgeHealth.starting
    /// How often the helper has ended since one last ran for a while.
    private var failures = 0
    private var launchedAt: Date?
    /// This helper has said something, so it runs.
    private var hasSpoken = false
    /// macOS lets this helper read nothing. The next one may still end for another reason.
    private var isRefused = false
    /// Questions this helper has not answered yet.
    private var unanswered = 0
    private var restartDelay: TimeInterval = 1

    public init(presence: NowPlayingPresence = NowPlayingPresence()) {
        self.presence = presence
    }

    /// Whether `content`'s artwork may keep the previous cover on screen while it loads: only for a
    /// track change within the same player (the same bundle identifier, or none on both), and
    /// never after the player reported nothing, since what follows may be another player.
    public func holdsPreviousArtwork(for content: NowPlayingContent) -> Bool {
        guard let current, !reportedEmpty else { return false }
        // MediaRemote names nearly every player; two tracks naming none are taken as one player so a track change keeps its cover.
        return current.sourceBundleID == content.sourceBundleID
    }

    public mutating func handle(_ input: Input, at now: Date) -> [Action] {
        var actions: [Action] = []
        if case .start = input {
            isRunning = true
            return [.launchHelper]
        }
        if case .rules(let rules) = input { self.rules = rules }
        let hasNewLinger = presence.pausedLinger != rules.pausedLinger
        presence.pausedLinger = rules.pausedLinger
        guard isRunning else { return [] }

        switch input {
        case .start:
            break

        case .launched:
            (launchedAt, hasSpoken, isRefused, unanswered) = (now, false, false, 0)
            if failures == 0, health != .refused { health = .starting }

        case .launchFailed:
            failed(at: now, &actions)

        case .helperMissing:
            health = .missing

        case .helperSpoke:
            if unanswered == 0 {
                health = .working
            } else if !hasSpoken {
                // macOS has let it run, so what it was asked at its start is answered at once now.
                set(.answer, now.addingTimeInterval(Self.answerWithin), &actions)
            }
            hasSpoken = true

        case .helperAnswered:
            health = .working
            hasSpoken = true
            unanswered = max(0, unanswered - 1)
            // Each question has its answer. One that follows the first must not go unnoticed because of it.
            set(.answer, unanswered == 0 ? nil : now.addingTimeInterval(Self.answerWithin), &actions)

        case .helperRefused:
            (health, isRefused) = (.refused, true)
            report = .unknown

        case .asked:
            guard launchedAt != nil else { break }
            unanswered += 1
            // Later questions do not push back the time by which the first must be answered.
            if deadlines[.answer] == nil { set(.answer, now.addingTimeInterval(hasSpoken ? Self.answerWithin : Self.startWithin), &actions) }

        case .restart:
            (failures, restartDelay, launchedAt, health, isRefused) = (0, 1, nil, .starting, false)
            set(.restart, nil, &actions)
            set(.answer, nil, &actions)
            letGoUnlessReported(at: now, &actions)
            actions.append(.launchHelper)

        case .rules:
            if let current, rules.ignores(current) {
                ignored = current
                end(&actions)
            } else if let ignored, !rules.ignores(ignored) {
                actions += handle(.state(ignored), at: now)
            } else if hasNewLinger, let current, !current.isPlaying, !reportedEmpty {
                presence.received(playing: false, at: now)
                set(.presence, presence.deadline, &actions)
            }

        case .state(let content):
            report = .track(content)
            reportedEmpty = false
            set(.stale, nil, &actions)
            ignored = rules.ignores(content) ? content : nil
            guard ignored == nil else {
                // It has taken the place of whatever played before, and the buttons would reach it.
                end(&actions)
                break
            }
            let isNewItem = current.map { content.isDifferentTrack(from: $0) } ?? true
            let resumed = current.map { !$0.isPlaying && content.isPlaying } ?? false
            current = content
            presence.received(playing: content.isPlaying, at: now)
            set(.presence, presence.deadline, &actions)
            let peek: Peek = isNewItem && content.isPlaying ? .always : (resumed ? .ifAbsent : .none)
            actions.append(.show(content, peek: peek))

        case .empty:
            // Players report no item for a moment between tracks; only a lasting gap ends the activity.
            set(.stale, nil, &actions)
            (ignored, report) = (nil, .empty)
            if current != nil { reportedEmpty = true }
            actions.append(.endArtworkHold)
            presence.receivedEmpty(at: now)
            set(.presence, presence.deadline, &actions)

        case .helperDied:
            // Only a helper that worked for a while earns a fast restart; one that keeps dying backs off.
            if hasSpoken, let launchedAt, now.timeIntervalSince(launchedAt) > Self.healthyRun { (failures, restartDelay) = (0, 1) }
            launchedAt = nil
            set(.answer, nil, &actions)
            letGoUnlessReported(at: now, &actions)
            failed(at: now, &actions)

        case .timerFired(let deadline, let playerSounds):
            guard let due = deadlines[deadline] else { break }
            // Dispatch and wall clocks can disagree slightly; a timer that fires early waits out the rest.
            if now < due {
                actions.append(.schedule(deadline, at: due))
                break
            }
            deadlines[deadline] = nil
            switch deadline {
            case .presence:
                if playerSounds, !reportedEmpty, rules.pausedLinger > 0 {
                    presence.received(playing: false, at: now)
                    set(.presence, presence.deadline, &actions)
                } else if presence.tick(at: now) {
                    end(&actions)
                }
            case .stale:
                report = .unknown
                end(&actions)
            case .restart:
                actions.append(.launchHelper)
            case .answer:
                actions.append(.stopHelper)
                actions += handle(.helperDied, at: now)
            }

        case .stop:
            end(&actions)
            for deadline in Deadline.allCases { set(deadline, nil, &actions) }
            isRunning = false
            launchedAt = nil
            (ignored, report) = (nil, .unknown)
        }
        return actions
    }

    private mutating func end(_ actions: inout [Action]) {
        presence.reset()
        reportedEmpty = false
        set(.presence, nil, &actions)
        guard current != nil else { return }
        current = nil
        actions.append(.end)
    }

    /// The helper is gone. What it reported last stays for a moment, so that a restart does not show. The first
    /// death sets the deadline; later ones must not push it back.
    private mutating func letGoUnlessReported(at now: Date, _ actions: inout [Action]) {
        (ignored, report) = (nil, .restarting)
        if deadlines[.stale] == nil { set(.stale, now.addingTimeInterval(Self.staleAfter), &actions) }
    }

    /// Restarts with backoff, so a helper that cannot run never becomes a busy loop.
    private mutating func failed(at now: Date, _ actions: inout [Action]) {
        failures += 1
        guard !isRefused else { return set(.restart, now.addingTimeInterval(Self.refusedRestartDelay), &actions) }
        health = .restarting(failures: failures)
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, Self.maximumRestartDelay)
        set(.restart, now.addingTimeInterval(delay), &actions)
    }

    private mutating func set(_ deadline: Deadline, _ date: Date?, _ actions: inout [Action]) {
        guard deadlines[deadline] != date else { return }
        deadlines[deadline] = date
        actions.append(date.map { .schedule(deadline, at: $0) } ?? .cancel(deadline))
    }
}
