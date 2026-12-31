import Foundation

/// Quick duration presets for Lilt's built-in Stay Awake (caffeinate) control.
public enum KeepAwakePreset: String, CaseIterable, Equatable, Hashable, Sendable {
    case minutes15
    case minutes30
    case hour1
    case hours2
    case indefinite

    public var duration: TimeInterval? {
        switch self {
        case .minutes15: 15 * 60
        case .minutes30: 30 * 60
        case .hour1: 60 * 60
        case .hours2: 2 * 60 * 60
        case .indefinite: nil
        }
    }

    public var title: String {
        switch self {
        case .minutes15: "15 minutes"
        case .minutes30: "30 minutes"
        case .hour1: "1 hour"
        case .hours2: "2 hours"
        case .indefinite: "Indefinite"
        }
    }

    public var shortTitle: String {
        switch self {
        case .minutes15: "15m"
        case .minutes30: "30m"
        case .hour1: "1h"
        case .hours2: "2h"
        case .indefinite: "Forever"
        }
    }
}

/// Active state of a Stay Awake display-sleep assertion.
public struct KeepAwakeState: Equatable, Sendable {
    public var isActive: Bool
    public var startedAt: Date?
    /// Nil while active means the assertion stays on until turned off manually.
    public var endsAt: Date?

    public init(isActive: Bool = false, startedAt: Date? = nil, endsAt: Date? = nil) {
        self.isActive = isActive
        self.startedAt = startedAt
        self.endsAt = endsAt
    }
}

public enum KeepAwakeEvent: Equatable, Sendable {
    /// Starts or replaces Stay Awake. Nil duration stays awake indefinitely.
    case start(duration: TimeInterval?)
    /// Turns off if active; otherwise starts with `defaultDuration`.
    case toggle(defaultDuration: TimeInterval?)
    /// Adds time to a timed session, or starts a new session if inactive. No-op while indefinite.
    case extend(by: TimeInterval)
    /// Turns Stay Awake off and releases the power assertion.
    case stop
    /// Re-evaluates whether a timed session has expired.
    case checkClock
    /// The Mac's clock was set this much forward, or back. A session lasts as long as it was asked for.
    case clockMoved(by: TimeInterval)
    /// macOS did not give the assertion that was asked for.
    case holdFailed
}

public enum KeepAwakeEffect: Equatable, Sendable {
    /// Hold the display-sleep assertion for this long, or until it is released, in place of the one held before.
    case hold(for: TimeInterval?)
    case release
    /// Publish or update the Stay Awake activity on the island.
    case publish(Activity, alert: Bool)
    /// Remove the Stay Awake activity from the island.
    case end(ActivityID)
    /// Schedule a single strict wake-up at `Date`, or cancel if nil.
    case wake(at: Date?)
    /// Play a subtle chime when a timed Stay Awake session finishes naturally.
    case chime
}

/// Pure reducer for Stay Awake (native macOS display-sleep prevention).
public struct KeepAwakeLedger: Sendable {
    public static let activityID: ActivityID = "keepawake"
    public static let source = "keepawake"
    public static let extendActionID = "extend"
    public static let noLimitActionID = "nolimit"
    public static let stopActionID = "stop"
    public static let defaultDuration: TimeInterval = 60 * 60
    public static let maximumDuration: TimeInterval = 24 * 60 * 60
    public static let accent = ActivityColor(red: 1.0, green: 0.68, blue: 0.14)

    public private(set) var state = KeepAwakeState()
    private var held: Hold?
    private var wakeUp: Date?

    private struct Hold: Equatable {
        /// Nil: until it is released.
        var until: Date?
    }

    public init() {}

    public mutating func reduce(_ event: KeepAwakeEvent, now: Date) -> [KeepAwakeEffect] {
        var effects: [KeepAwakeEffect] = []
        var shouldAlert = false
        var expiredNaturally = false

        switch event {
        case .start(let duration):
            let clamped = duration.map { min(Self.maximumDuration, max(1, $0)) }
            let wasActive = state.isActive
            state = KeepAwakeState(
                isActive: true,
                startedAt: state.startedAt ?? now,
                endsAt: clamped.map { now.addingTimeInterval($0) }
            )
            shouldAlert = !wasActive

        case .toggle(let defaultDuration):
            if state.isActive {
                state = KeepAwakeState()
            } else {
                let clamped = defaultDuration.map { min(Self.maximumDuration, max(1, $0)) }
                state = KeepAwakeState(
                    isActive: true,
                    startedAt: now,
                    endsAt: clamped.map { now.addingTimeInterval($0) }
                )
                shouldAlert = true
            }

        case .extend(let seconds):
            guard seconds > 0 else { break }
            if !state.isActive {
                let clamped = min(Self.maximumDuration, seconds)
                state = KeepAwakeState(isActive: true, startedAt: now, endsAt: now.addingTimeInterval(clamped))
                shouldAlert = true
            } else if let currentEnd = state.endsAt {
                let remaining = max(0, currentEnd.timeIntervalSince(now))
                let nextDuration = min(Self.maximumDuration, remaining + seconds)
                state.endsAt = now.addingTimeInterval(nextDuration)
            }

        case .stop:
            guard state.isActive else { break }
            state = KeepAwakeState()

        case .clockMoved(let seconds):
            guard state.isActive else { break }
            state.startedAt = state.startedAt?.addingTimeInterval(seconds)
            state.endsAt = state.endsAt?.addingTimeInterval(seconds)

        case .holdFailed:
            state = KeepAwakeState()
            held = nil
            effects.append(.end(Self.activityID))
            effects.append(.publish(Self.refusal(at: now), alert: true))

        case .checkClock:
            if state.isActive, let endsAt = state.endsAt, endsAt <= now {
                state = KeepAwakeState()
                expiredNaturally = true
            } else {
                // Clock may have moved while still active: re-arm the wake-up.
                wakeUp = nil
            }
        }

        // Handle expiry if a start/extend somehow landed at or before `now`.
        if state.isActive, let endsAt = state.endsAt, endsAt <= now {
            state = KeepAwakeState()
            expiredNaturally = true
        }

        let hold = state.isActive ? Hold(until: state.endsAt) : nil
        if hold != held {
            held = hold
            effects.append(hold == nil ? .release : .hold(for: state.endsAt?.timeIntervalSince(now)))
        }

        if state.isActive {
            effects.append(.publish(makeActivity(startedAt: state.startedAt ?? now), alert: shouldAlert))
        } else if event == .stop || event.isToggle || expiredNaturally {
            effects.append(.end(Self.activityID))
        }

        if expiredNaturally {
            effects.append(.chime)
        }

        let desiredWake = state.isActive ? state.endsAt : nil
        if desiredWake != wakeUp {
            wakeUp = desiredWake
            effects.append(.wake(at: desiredWake))
        }

        return effects
    }

    private static func refusal(at now: Date) -> Activity {
        Activity(id: "keepawake-refused", source: source, priority: .active,
                 content: .generic(GenericContent(title: "Stay Awake did not turn on", subtitle: "macOS did not let Lilt keep the display on.",
                                                  symbol: "exclamationmark.triangle.fill", accent: accent)),
                 startedAt: now, expiresAt: now + 6)
    }

    private func makeActivity(startedAt: Date) -> Activity {
        let subtitle = state.endsAt == nil ? "The display stays on until you turn this off" : "The display stays on"
        var actions: [ActivityAction] = []
        if state.endsAt != nil {
            actions.append(ActivityAction(id: Self.extendActionID, title: "+30 min", symbol: nil))
            actions.append(ActivityAction(id: Self.noLimitActionID, title: "No Limit", symbol: "infinity"))
        }
        actions.append(ActivityAction(id: Self.stopActionID, title: "Turn Off", symbol: "power"))
        return Activity(
            id: Self.activityID,
            source: Self.source,
            priority: .ambient,
            content: .generic(GenericContent(
                title: "Stay Awake",
                subtitle: subtitle,
                symbol: "cup.and.saucer.fill",
                countdownTo: state.endsAt,
                accent: Self.accent,
                actions: actions
            )),
            startedAt: startedAt
        )
    }
}

private extension KeepAwakeEvent {
    var isToggle: Bool {
        if case .toggle = self { return true }
        return false
    }
}
