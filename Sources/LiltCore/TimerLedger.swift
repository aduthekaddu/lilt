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
    public var focus: FocusSession?

    public init(label: String, duration: TimeInterval, startedAt: Date, clock: Clock, focus: FocusSession? = nil) {
        self.label = label
        self.duration = duration
        self.startedAt = startedAt
        self.clock = clock
        self.focus = focus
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
        var focus: FocusSession?
        if let rawKind = entry["focusKind"] as? String, let kind = FocusSession.Kind(rawValue: rawKind) {
            focus = FocusSession(
                kind: kind,
                completedFocusBlocks: entry["focusBlocks"] as? Int ?? 0,
                focusDuration: entry["focusDuration"] as? TimeInterval ?? FocusSession.defaultFocusDuration,
                shortBreakDuration: entry["shortBreakDuration"] as? TimeInterval ?? FocusSession.defaultShortBreakDuration,
                longBreakDuration: entry["longBreakDuration"] as? TimeInterval ?? FocusSession.defaultLongBreakDuration,
                blocksBeforeLongBreak: entry["blocksBeforeLongBreak"] as? Int ?? FocusSession.defaultBlocksBeforeLongBreak
            )
        }
        self.init(label: label, duration: duration, startedAt: startedAt, clock: clock, focus: focus)
    }

    public var propertyList: [String: Any] {
        var entry: [String: Any] = ["label": label, "duration": duration, "startedAt": startedAt]
        switch clock {
        case .running(let endsAt): entry["endsAt"] = endsAt
        case .paused(let remaining): entry["remaining"] = remaining
        }
        if let focus {
            entry["focusKind"] = focus.kind.rawValue
            entry["focusBlocks"] = focus.completedFocusBlocks
            entry["focusDuration"] = focus.focusDuration
            entry["shortBreakDuration"] = focus.shortBreakDuration
            entry["longBreakDuration"] = focus.longBreakDuration
            entry["blocksBeforeLongBreak"] = focus.blocksBeforeLongBreak
        }
        return entry
    }
}

/// Parses quick custom timer input such as "15m tea", "45m", "1h30m bake", or "90s".
public enum CustomTimerInput {
    /// Returns duration in seconds (1s...24h) and a clean display label, or nil when invalid. The length stands in
    /// front ("15m tea", "1 h 30 min tea") or at the end ("tea 15m"); a bare number means minutes.
    public static func parse(_ raw: String) -> (duration: TimeInterval, label: String)? {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        // The most words first, so that "15 min tea" is not a timer named "min tea", nor "tea 1h 30m" one named "tea 1h".
        let counts = (1...7).reversed().filter { $0 <= words.count }
        let places = counts.map { (words.prefix($0), words.dropFirst($0)) } + counts.map { (words.suffix($0), words.dropLast($0)) }
        for (length, name) in places {
            guard let duration = seconds(length) else { continue }
            // Too long is still meant as a length: "25 hours" is not 25 minutes of "hours".
            guard (1...86_400).contains(duration) else { return nil }
            let label = String(name.joined(separator: " ").prefix(TimerLedger.maximumNameLength))
            return (duration, label.isEmpty ? defaultLabel(for: duration) : label)
        }
        return nil
    }

    private static let units: [(names: Set<String>, seconds: TimeInterval)] = [
        (["s", "sec", "secs", "second", "seconds"], 1),
        (["m", "min", "mins", "minute", "minutes"], 60),
        (["h", "hr", "hrs", "hour", "hours"], 3600),
    ]

    /// "15", or numbers with their units, the larger ones first: "15m", "1h30m", "1h 30m", "1 hour and 30 minutes".
    private static func seconds(_ words: ArraySlice<String>) -> TimeInterval? {
        var rest = words.joined(separator: " ").lowercased().replacing(" and ", with: " ")[...]
        var total = 0.0, unit = TimeInterval.infinity
        while !rest.isEmpty {
            let number = rest.prefix { $0.isASCII && $0.isNumber || $0 == "." }
            guard let count = Double(number) else { return nil }
            if number.count == rest.count, unit == .infinity { return count * 60 }
            rest = rest.dropFirst(number.count).drop { $0 == " " }
            let name = String(rest.prefix(while: \.isLetter))
            rest = rest.dropFirst(name.count).drop { $0 == " " }
            guard let next = units.first(where: { $0.names.contains(name) })?.seconds, next < unit else { return nil }
            unit = next
            total += count * unit
        }
        return total
    }

    private static func defaultLabel(for duration: TimeInterval) -> String {
        let total = Int(duration.rounded())
        if total >= 3600, total.isMultiple(of: 3600) {
            let h = total / 3600
            return h == 1 ? "1 hr" : "\(h) hr"
        }
        if total >= 60, total.isMultiple(of: 60) {
            return "\(total / 60) min"
        }
        return "\(total)s"
    }
}

/// What happens to timers: user actions, launch, and the clock.
public enum TimerEvent: Equatable, Sendable {
    /// The app launched with these saved timers, oldest first.
    case launch(saved: [SavedTimer])
    case start(duration: TimeInterval, label: String)
    /// Starts a Focus Studio Pomodoro timer (focus, short break, or long break).
    case startFocus(FocusSession)
    /// Advances a finished or active Focus Studio timer to the next Pomodoro phase.
    case advanceFocus(ActivityID)
    /// Pauses a running timer and resumes a paused one.
    case toggle(ActivityID)
    case extend(ActivityID, by: TimeInterval)
    /// The user typed this name.
    case rename(ActivityID, String)
    case cancel(ActivityID)
    /// Brings back the timer cancelled last, while it is offered.
    case undo
    /// The time to take back offer `number` is up (`TimerEffect.expireUndo`).
    case undoExpired(number: Int)
    /// The wake-up went off (it may be early; the ledger decides), or the system clock was set.
    case checkClock
}

/// What the app must do after an event.
public enum TimerEffect: Equatable, Sendable {
    /// Show this timer. `alert` makes it peek.
    case publish(Activity, alert: Bool)
    /// End this timer's activity: the user dismissed it, or can no longer bring it back.
    case end(ActivityID)
    /// Send `undoExpired` with this number after so many seconds.
    case expireUndo(number: Int, after: TimeInterval)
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
/// - Undo: the timer cancelled last is offered back for a few seconds (`UndoOffer`). It stays on
///   the island as stopped, and is neither saved nor counted. Undo puts it back at its place, with
///   the end it had or the time it had left. If that end has passed meanwhile it finishes there
///   and then, since it would have rung by now. A new timer that takes the last free place ends
///   the offer.
/// - Names: no two timers on the island have the same name. A new one whose name is taken gets the
///   first free number after it ("5 min 2"), which stays with it until it leaves the island.
public struct TimerLedger: Sendable {
    public static let maximumTimers = 8
    public static let finishedLinger: TimeInterval = 45
    public static let missedLimit: TimeInterval = 86_400
    public static let maximumNameLength = 40

    private struct Entry: Equatable, Sendable {
        /// Its place among all timers of this launch.
        let number: Int
        var timer: SavedTimer

        var id: ActivityID { TimerLedger.id(number) }

        /// The phase of a timer that is neither finished nor stopped.
        var phase: TimerContent.Phase {
            switch timer.clock {
            case .running(let endsAt): .running(endsAt: endsAt)
            case .paused(let remaining): .paused(remaining: remaining)
            }
        }

        /// What the island shows.
        func activity(_ phase: TimerContent.Phase, until: Date? = nil) -> Activity {
            Activity(id: id, source: "timer", priority: phase == .finished ? .urgent : .active,
                     content: .timer(TimerContent(label: timer.label, duration: timer.duration, phase: phase, focus: timer.focus)),
                     startedAt: timer.startedAt, expiresAt: until)
        }

        func stopped(at now: Date) -> Activity { activity(.stopped(remaining: timer.remaining(at: now))) }
    }

    /// A finished timer that is still on the island.
    private struct Finished: Sendable {
        var entry: Entry
        let until: Date

        var activity: Activity { entry.activity(.finished, until: until) }
    }

    /// Unfinished timers, oldest first.
    private var entries: [Entry] = []
    private var finished: [Finished] = []
    private var undo = UndoOffer<Entry>()
    private var count = 0
    /// The list last saved, or read at launch.
    private var persisted: [SavedTimer] = []
    /// The wake-up last asked for and not yet spent.
    private var wakeUp: Date?

    public init() {}

    public var ids: [ActivityID] { timers.map(\.id) }

    /// Whether a Focus block runs now, so the focus soundscape plays (`FocusSoundscape.plays(during:)`).
    public var isFocusing: Bool {
        FocusSoundscape.plays(during: entries.map { TimerContent(label: $0.timer.label, duration: $0.timer.duration, phase: $0.phase, focus: $0.timer.focus) })
    }

    /// The timer Undo would bring back.
    private var offered: [Entry] { undo.removed.map { [$0] } ?? [] }

    /// The timers on the island: unfinished, stopped with Undo on offer, and finished.
    private var timers: [Entry] { entries + offered + finished.map(\.entry) }

    private static func id(_ number: Int) -> ActivityID { ActivityID("timer.\(number)") }

    /// The ID the next timer gets, or nil when there are already `maximumTimers`.
    public var nextID: ActivityID? {
        entries.count < Self.maximumTimers ? Self.id(count + 1) : nil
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
            effects.append(.publish(entry.activity(entry.phase), alert: isNew && event.isStart))
        }
        let until = now.addingTimeInterval(Self.finishedLinger)
        for entry in ended {
            let rung = Finished(entry: entry, until: until)
            finished.append(rung)
            effects.append(.publish(rung.activity, alert: true))
        }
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
            if entries.count == Self.maximumTimers { return endOffer() }

        case .startFocus(let session):
            let duration = session.duration
            add(SavedTimer(label: session.label, duration: duration, startedAt: now,
                           clock: .running(endsAt: now.addingTimeInterval(duration)), focus: session))
            if entries.count == Self.maximumTimers { return endOffer() }

        case .advanceFocus(let id):
            let previous: FocusSession?
            var endEffects: [TimerEffect] = []
            if let index = finished.firstIndex(where: { $0.entry.id == id }) {
                guard entries.count < Self.maximumTimers else { return [] }
                previous = finished.remove(at: index).entry.timer.focus
                endEffects.append(.end(id))
            } else if let index = entries.firstIndex(where: { $0.id == id }) {
                previous = entries.remove(at: index).timer.focus
                endEffects.append(.end(id))
            } else {
                previous = nil
            }
            guard let previous else { return endEffects }
            let nextSession = previous.next()
            let duration = nextSession.duration
            add(SavedTimer(label: nextSession.label, duration: duration, startedAt: now,
                           clock: .running(endsAt: now.addingTimeInterval(duration)), focus: nextSession))
            if entries.count == Self.maximumTimers { endEffects += endOffer() }
            return endEffects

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

        case .rename(let id, let typed):
            let name = String(typed.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.maximumNameLength))
            guard !name.isEmpty, let entry = timers.first(where: { $0.id == id }), entry.timer.label != name else { break }
            let label = freeName(name, for: id)
            // It can end, or be stopped, while its name is being typed.
            if let index = entries.firstIndex(where: { $0.id == id }) {
                entries[index].timer.label = label
            } else if let index = finished.firstIndex(where: { $0.entry.id == id }) {
                finished[index].entry.timer.label = label
                return [.publish(finished[index].activity, alert: false)]
            } else {
                undo.removed?.timer.label = label
                return offered.map { .publish($0.stopped(at: now), alert: false) }
            }

        case .cancel(let id):
            if let index = entries.firstIndex(where: { $0.id == id }) {
                let entry = entries.remove(at: index)
                let replaced = endOffer()
                undo.offer(entry)
                return replaced + [.publish(entry.stopped(at: now), alert: false),
                                   .expireUndo(number: undo.number, after: undo.duration)]
            }
            // A finished one is dismissed. One already stopped stays on offer.
            if let index = finished.firstIndex(where: { $0.entry.id == id }) {
                finished.remove(at: index)
                return [.end(id)]
            }

        case .undo:
            guard let entry = undo.take() else { break }
            entries.insert(entry, at: entries.firstIndex { $0.number > entry.number } ?? entries.endIndex)

        case .undoExpired(let number):
            return undo.expire(number).map { [.end($0.id)] } ?? []

        case .checkClock:
            // The wake-up is spent, or was set by a clock that has since changed: ask again.
            wakeUp = nil
        }
        return []
    }

    private mutating func add(_ timer: SavedTimer) {
        guard entries.count < Self.maximumTimers else { return }
        count += 1
        var timer = timer
        timer.label = freeName(timer.label)
        entries.append(Entry(number: count, timer: timer))
    }

    private mutating func endOffer() -> [TimerEffect] {
        undo.take().map { [.end($0.id)] } ?? []
    }

    /// `name`, with the first free number after it if a timer on the island other than `id` has it.
    private func freeName(_ name: String, for id: ActivityID? = nil) -> String {
        let taken = Set(timers.filter { $0.id != id }.map(\.timer.label))
        guard taken.contains(name) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)") { number += 1 }
        return "\(name) \(number)"
    }
}

extension TimerEvent {
    fileprivate var isStart: Bool {
        switch self {
        case .start, .startFocus: true
        default: false
        }
    }
}

extension SavedTimer {
    fileprivate func hasEnded(at now: Date) -> Bool {
        if case .running(let endsAt) = clock { endsAt <= now } else { false }
    }

    fileprivate func remaining(at now: Date) -> TimeInterval {
        switch clock {
        case .running(let endsAt): max(0, endsAt.timeIntervalSince(now))
        case .paused(let remaining): remaining
        }
    }

    fileprivate func wasMissed(at now: Date) -> Bool {
        if case .running(let endsAt) = clock { now.timeIntervalSince(endsAt) > TimerLedger.missedLimit } else { false }
    }
}
