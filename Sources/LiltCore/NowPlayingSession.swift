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
        /// A timer for this deadline went off. It may be early; the session decides.
        case timerFired(Deadline)
        case stop
    }

    public enum Action: Equatable, Sendable {
        case show(NowPlayingContent, peek: Peek)
        case end
        /// Replaces any timer already set for this deadline.
        case schedule(Deadline, at: Date)
        case cancel(Deadline)
        case launchHelper
        /// Stop holding the previous cover while a new one loads (`ArtworkHold.endHold`).
        case endArtworkHold
    }

    public static let staleAfter: TimeInterval = 5
    /// A helper that ran this long before dying earns a fast restart again.
    public static let healthyRun: TimeInterval = 30
    public static let maximumRestartDelay: TimeInterval = 60

    public private(set) var presence: NowPlayingPresence
    public private(set) var current: NowPlayingContent?
    /// What the player said last, also when it does not show: an ignored app's track, or one that is paused for long.
    public private(set) var reported: NowPlayingContent?
    public private(set) var rules = NowPlayingRules()
    /// What an ignored app plays. It shows if the user takes the app back.
    private var ignored: NowPlayingContent?
    public private(set) var deadlines: [Deadline: Date] = [:]
    public private(set) var isRunning = false
    /// The player reported no item and no state has arrived since: the empty-state grace period.
    public private(set) var reportedEmpty = false
    private var launchedAt: Date?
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
            launchedAt = now

        case .launchFailed:
            scheduleRestart(at: now, &actions)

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
            reported = content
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
            (ignored, reported) = (nil, nil)
            if current != nil { reportedEmpty = true }
            actions.append(.endArtworkHold)
            presence.receivedEmpty(at: now)
            set(.presence, presence.deadline, &actions)

        case .helperDied:
            // Only a helper that ran for a while earns a fast restart; one that keeps dying backs off.
            if let launchedAt, now.timeIntervalSince(launchedAt) > Self.healthyRun { restartDelay = 1 }
            launchedAt = nil
            (ignored, reported) = (nil, nil)
            // The first death sets the stale deadline; later deaths must not push it back.
            if deadlines[.stale] == nil { set(.stale, now.addingTimeInterval(Self.staleAfter), &actions) }
            scheduleRestart(at: now, &actions)

        case .timerFired(let deadline):
            guard let due = deadlines[deadline] else { break }
            // Dispatch and wall clocks can disagree slightly; a timer that fires early waits out the rest.
            if now < due {
                actions.append(.schedule(deadline, at: due))
                break
            }
            deadlines[deadline] = nil
            switch deadline {
            case .presence:
                if presence.tick(at: now) { end(&actions) }
            case .stale:
                end(&actions)
            case .restart:
                actions.append(.launchHelper)
            }

        case .stop:
            end(&actions)
            for deadline in Deadline.allCases { set(deadline, nil, &actions) }
            isRunning = false
            launchedAt = nil
            (ignored, reported) = (nil, nil)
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

    /// Restarts with backoff, so a helper that cannot run never becomes a busy loop.
    private mutating func scheduleRestart(at now: Date, _ actions: inout [Action]) {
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
