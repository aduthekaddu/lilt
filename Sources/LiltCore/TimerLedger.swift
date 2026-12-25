import Foundation

/// A timer that has not finished, as the ledger holds it and as it is saved between launches.
public struct SavedTimer: Equatable, Sendable {
    /// A running timer is saved by when it ends, so time spent asleep or closed counts. A paused
    /// one is saved by what it has left.
    public enum Clock: Equatable, Sendable {
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
    }

    public var label: String
    /// The whole length, including any time added since. The time left never exceeds it.
    public var duration: TimeInterval
    public var startedAt: Date
    public var clock: Clock

    public init(label: String, duration: TimeInterval, startedAt: Date, clock: Clock) {
        self.label = label
        self.duration = duration
        self.startedAt = startedAt
        self.clock = clock
    }

    /// Far past anything Lilt can start or extend to. A damaged duration beyond it would
    /// overflow the text that counts down.
    static let longestDuration: TimeInterval = 30 * 86_400

    /// Reads one saved entry. Nil if any part of it is missing, of another type or out of range,
    /// so a damaged entry is dropped on its own.
    public init?(propertyList: Any) {
        guard let entry = propertyList as? [String: Any],
              let label = entry["label"] as? String,
              let duration = entry["duration"] as? TimeInterval, duration > 0, duration <= Self.longestDuration,
              let startedAt = entry["startedAt"] as? Date, startedAt.timeIntervalSinceReferenceDate.isFinite
        else { return nil }
        let clock: Clock
        switch (entry["endsAt"] as? Date, entry["remaining"] as? TimeInterval) {
        case (let endsAt?, nil) where endsAt.timeIntervalSinceReferenceDate.isFinite: clock = .running(endsAt: endsAt)
        case (nil, let remaining?) where remaining > 0: clock = .paused(remaining: min(remaining, duration))
        default: return nil
        }
        self.init(label: label, duration: duration, startedAt: startedAt, clock: clock)
    }

    public var propertyList: [String: Any] {
        var entry: [String: Any] = ["label": label, "duration": duration, "startedAt": startedAt]
        switch clock {
        case .running(let endsAt): entry["endsAt"] = endsAt
        case .paused(let remaining): entry["remaining"] = remaining
        }
        return entry
    }
}

/// What happens to timers: user actions, launch, and the clock.
public enum TimerEvent: Equatable, Sendable {
    /// The app launched with these saved timers, oldest first.
    case launch(saved: [SavedTimer])
    case start(duration: TimeInterval, label: String)
    /// Pauses a running timer and resumes a paused one.
    case toggle(ActivityID)
    case extend(ActivityID, by: TimeInterval)
    case cancel(ActivityID)
    /// The wake-up went off (it may be early; the ledger decides), or the system clock was set.
    case checkClock
}

/// What the app must do after an event.
public enum TimerEffect: Equatable, Sendable {
    /// Show this timer. `alert` makes it peek.
    case publish(Activity, alert: Bool)
    /// End this timer's activity: the user stopped it.
    case end(ActivityID)
    /// Play the finished sound, once however many timers finished together.
    case chime
    /// Send `checkClock` at this wall-clock time, replacing any earlier wake-up. Nil: nothing to wait for.
    case wake(at: Date?)
    /// Save these timers, oldest first.
    case save([SavedTimer])
}

/// The timers as data: which are unfinished and every rule about them. The app shows, wakes,
/// chimes and saves when the ledger says so.
///
/// - Finishing: after every event, a running timer whose end has passed finishes. It leaves the
///   ledger, so it is announced exactly once, and its activity stays for `finishedLinger`.
/// - Saving: `.save` goes out whenever the unfinished timers differ from the list last saved, so
///   a crash loses nothing. It comes after the announcement: a crash between the two repeats a
///   finished moment rather than losing it.
/// - Launch: saved timers come back without a peek. One that ended while the app was not running
///   finishes now, unless it ended more than `missedLimit` ago; that one is dropped.
/// - Clock: a timer's end is a wall-clock date. If the clock is set back, the time left would grow
///   past the timer's duration, so it is cut to the duration.
/// - Identity: every timer gets its ID here, restored ones included, from one count. IDs are not
///   saved, so a restored timer cannot take the ID of a new one.
/// - Names: no two timers on the island have the same name. A new one whose name is taken gets the
///   first free number after it ("5 min 2"), which stays with it until it leaves the island.
public struct TimerLedger: Sendable {
    public static let maximumTimers = 8
    public static let finishedLinger: TimeInterval = 45
    public static let missedLimit: TimeInterval = 86_400

    private struct Entry: Equatable, Sendable {
        let id: ActivityID
        var timer: SavedTimer

        /// What the island shows; `finishedAt` is nil until the timer has finished.
        func activity(finishedAt: Date? = nil) -> Activity {
            // A paused timer has no end; nothing reads this date until it runs again.
            var content = TimerContent(label: timer.label, duration: timer.duration, endsAt: timer.startedAt,
                                       isFinished: finishedAt != nil)
            switch timer.clock {
            case .running(let endsAt): content.endsAt = endsAt
            case .paused(let remaining): content.pausedRemaining = remaining
            }
            return Activity(id: id, source: "timer", priority: finishedAt == nil ? .active : .urgent, content: .timer(content),
                            startedAt: timer.startedAt, expiresAt: finishedAt?.addingTimeInterval(finishedLinger))
        }
    }

    /// A finished timer that is still on the island.
    private struct Finished: Sendable {
        let id: ActivityID
        let label: String
        let until: Date
    }

    /// Unfinished timers, oldest first.
    private var entries: [Entry] = []
    private var finished: [Finished] = []
    private var count = 0
    /// The list last saved, or read at launch.
    private var persisted: [SavedTimer] = []
    /// The wake-up last asked for and not yet spent.
    private var wakeUp: Date?

    public init() {}

    /// The timers on the island.
    public var ids: [ActivityID] { entries.map(\.id) + finished.map(\.id) }

    /// The ID the next timer gets, or nil when there are already `maximumTimers`.
    public var nextID: ActivityID? {
        entries.count < Self.maximumTimers ? ActivityID("timer.\(count + 1)") : nil
    }

    public mutating func reduce(_ event: TimerEvent, now: Date) -> [TimerEffect] {
        let before = entries
        var effects = apply(event, now: now)
        for index in entries.indices {
            guard case .running(let endsAt) = entries[index].timer.clock else { continue }
            let latest = now.addingTimeInterval(entries[index].timer.duration)
            if endsAt > latest { entries[index].timer.clock = .running(endsAt: latest) }
        }
        let ended = entries.filter { $0.timer.hasEnded(at: now) }
        entries.removeAll { ended.contains($0) }
        for entry in entries where !before.contains(entry) {
            let isNew = !before.contains { $0.id == entry.id }
            effects.append(.publish(entry.activity(), alert: isNew && event.isStart))
        }
        finished += ended.map { Finished(id: $0.id, label: $0.timer.label, until: now.addingTimeInterval(Self.finishedLinger)) }
        for entry in ended { effects.append(.publish(entry.activity(finishedAt: now), alert: true)) }
        if !ended.isEmpty { effects.append(.chime) }

        let nextEnd = entries.compactMap { if case .running(let endsAt) = $0.timer.clock { endsAt } else { nil } }.min()
        if nextEnd != wakeUp {
            wakeUp = nextEnd
            effects.append(.wake(at: nextEnd))
        }
        let timers = entries.map(\.timer)
        if timers != persisted {
            persisted = timers
            effects.append(.save(timers))
        }
        return effects
    }

    private mutating func apply(_ event: TimerEvent, now: Date) -> [TimerEffect] {
        finished.removeAll { $0.until <= now }
        switch event {
        case .launch(let saved):
            persisted = saved
            for timer in saved.suffix(Self.maximumTimers) where !timer.wasMissed(at: now) { add(timer) }

        case .start(let duration, let label):
            add(SavedTimer(label: label, duration: duration, startedAt: now, clock: .running(endsAt: now.addingTimeInterval(duration))))

        case .toggle(let id):
            guard let index = entries.firstIndex(where: { $0.id == id }) else { break }
            switch entries[index].timer.clock {
            case .paused(let remaining):
                entries[index].timer.clock = .running(endsAt: now.addingTimeInterval(remaining))
            case .running(let endsAt):
                // At or past the end, before the wake-up has run, it finishes instead: pausing
                // would keep a timer with nothing left that never alerts.
                let remaining = endsAt.timeIntervalSince(now)
                if remaining > 0 { entries[index].timer.clock = .paused(remaining: remaining) }
            }

        case .extend(let id, let seconds):
            guard let index = entries.firstIndex(where: { $0.id == id }) else { break }
            entries[index].timer.duration += seconds
            switch entries[index].timer.clock {
            case .running(let endsAt): entries[index].timer.clock = .running(endsAt: endsAt.addingTimeInterval(seconds))
            case .paused(let remaining): entries[index].timer.clock = .paused(remaining: remaining + seconds)
            }

        case .cancel(let id):
            entries.removeAll { $0.id == id }
            finished.removeAll { $0.id == id }
            return [.end(id)]

        case .checkClock:
            // The wake-up is spent, or was set by a clock that has since changed: ask again.
            wakeUp = nil
        }
        return []
    }

    private mutating func add(_ timer: SavedTimer) {
        guard let id = nextID else { return }
        count += 1
        var timer = timer
        timer.label = freeName(timer.label)
        entries.append(Entry(id: id, timer: timer))
    }

    /// `name`, with the first free number after it if a timer on the island has it.
    private func freeName(_ name: String) -> String {
        let taken = Set(entries.map(\.timer.label) + finished.map(\.label))
        guard taken.contains(name) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)") { number += 1 }
        return "\(name) \(number)"
    }
}

extension TimerEvent {
    fileprivate var isStart: Bool { if case .start = self { true } else { false } }
}

extension SavedTimer {
    fileprivate func hasEnded(at now: Date) -> Bool {
        if case .running(let endsAt) = clock { endsAt <= now } else { false }
    }

    fileprivate func wasMissed(at now: Date) -> Bool {
        if case .running(let endsAt) = clock { now.timeIntervalSince(endsAt) > TimerLedger.missedLimit } else { false }
    }
}
