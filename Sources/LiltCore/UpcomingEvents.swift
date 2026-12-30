import Foundation

/// A calendar event as the upcoming-events rule needs it, read from EventKit by the app.
public struct CalendarEventFacts: Equatable, Sendable {
    /// Unique per occurrence, so each instance of a repeating event is its own activity.
    public var id: String
    public var title: String
    /// Nil for the rare event EventKit returns without one; such events are never shown.
    public var start: Date?
    public var isAllDay: Bool
    /// Cancelled, or declined by the user.
    public var isDeclined: Bool
    public var calendarTitle: String?
    public var color: ActivityColor?
    public var link: VideoCallLink?

    public init(id: String, title: String, start: Date?, isAllDay: Bool = false, isDeclined: Bool = false,
                calendarTitle: String? = nil, color: ActivityColor? = nil, link: VideoCallLink? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.isAllDay = isAllDay
        self.isDeclined = isDeclined
        self.calendarTitle = calendarTitle
        self.color = color
        self.link = link
    }
}

/// When an event is on the island: from ten minutes before it starts to five minutes after.
/// The source only wakes at those moments, and never sooner than a minute after its last look.
public enum UpcomingEvents {
    public static let lead: TimeInterval = 10 * 60
    public static let linger: TimeInterval = 5 * 60
    public static let minimumRefreshInterval: TimeInterval = 60
    /// How far ahead the source reads the calendar at least. It looks again before this runs out.
    public static let window: TimeInterval = 4 * 60 * 60
    public static let joinAction = ActivityAction(id: "join", title: "Join", symbol: "video.fill")

    public enum Phase: Equatable, Sendable {
        case upcoming, started
    }

    public static func phase(of event: CalendarEventFacts, at now: Date) -> Phase? {
        guard let start = event.start, !event.isAllDay, !event.isDeclined else { return nil }
        if now < start.addingTimeInterval(-lead) || now >= start.addingTimeInterval(linger) { return nil }
        return now < start ? .upcoming : .started
    }

    public static func activityID(for event: CalendarEventFacts) -> ActivityID { ActivityID("event:\(event.id)") }

    /// The event's activity in `phase`; it removes itself five minutes after the start. The start
    /// time in its subtitle is written for `timeZone` and `locale`, so the source rebuilds the
    /// activity when either changes.
    public static func activity(for event: CalendarEventFacts, phase: Phase, now: Date,
                                timeZone: TimeZone = .current, locale: Locale = .current) -> Activity? {
        guard let start = event.start else { return nil }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        style.locale = locale
        let when = phase == .upcoming ? start.formatted(style) : "Now"
        let subtitle = [when, event.calendarTitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = GenericContent(title: title.isEmpty ? "Event" : title, subtitle: subtitle,
                                     symbol: event.link == nil ? "calendar" : "video.fill",
                                     countdownTo: phase == .upcoming ? start : nil, accent: event.color,
                                     actions: event.link == nil ? [] : [joinAction])
        return Activity(id: activityID(for: event), source: "calendar", priority: .active, content: .generic(content),
                        startedAt: now, expiresAt: start.addingTimeInterval(linger))
    }

    /// How far a look at `now` reads: Home names the next event of the day, however late it is.
    public static func readsUntil(_ now: Date, calendar: Calendar = .current) -> Date {
        max(now.addingTimeInterval(window), calendar.dateInterval(of: .day, for: now)?.end ?? now)
    }

    /// The next event that starts today or, late in the evening, soon after midnight. For Home.
    public static func next(in events: [CalendarEventFacts], after now: Date, calendar: Calendar = .current) -> CalendarEventFacts? {
        events.filter { event in
            guard let start = event.start, !event.isAllDay, !event.isDeclined else { return false }
            return start > now && (calendar.isDate(start, inSameDayAs: now) || start < now.addingTimeInterval(window))
        }
        .min { ($0.start ?? now) < ($1.start ?? now) }
    }

    /// The next moment any event appears, starts or leaves, after `now`.
    public static func nextChange(in events: [CalendarEventFacts], after now: Date) -> Date? {
        events.flatMap { event -> [Date] in
            guard let start = event.start, !event.isAllDay, !event.isDeclined else { return [] }
            return [start.addingTimeInterval(-lead), start, start.addingTimeInterval(linger)]
        }
        .filter { $0 > now }
        .min()
    }

    /// When to look again after looking at `now`: at the next change, before the window read
    /// ahead runs out, and never within a minute of this look.
    public static func nextRefresh(in events: [CalendarEventFacts], after now: Date) -> Date {
        let horizon = now.addingTimeInterval(window - lead)
        let change = nextChange(in: events, after: now).map { min($0, horizon) } ?? horizon
        return max(change, now.addingTimeInterval(minimumRefreshInterval))
    }
}

/// When the upcoming-events source reads the calendar next. A read schedules the next one at the
/// next moment that matters (`UpcomingEvents.nextRefresh`). A change notification may bring that
/// read forward, never push it back, so a stream of notifications cannot postpone an event's
/// ten-minute mark; and no read follows another within a minute, however many notifications arrive.
public struct CalendarRefreshPlan: Equatable, Sendable {
    /// Notifications come in bursts (a sync sends many); the read waits this long to take them all.
    public static let settleDelay: TimeInterval = 1

    public private(set) var lastRead: Date?
    /// The read already scheduled, if any.
    public private(set) var next: Date?

    public init() {}

    /// The calendar was read at `now`; returns when to read it again.
    public mutating func read(at now: Date, events: [CalendarEventFacts]) -> Date {
        lastRead = now
        let date = UpcomingEvents.nextRefresh(in: events, after: now)
        next = date
        return date
    }

    /// Something may have changed at `now` (the calendar, the clock, a wake). Returns the new time
    /// of the next read if it moved, or nil if the read already scheduled stands.
    public mutating func changeNoticed(at now: Date) -> Date? {
        var earliest = now.addingTimeInterval(Self.settleDelay)
        // A clock set backwards leaves the last read in the future; measure the minute from now instead.
        if let lastRead { earliest = max(earliest, min(lastRead, now).addingTimeInterval(UpcomingEvents.minimumRefreshInterval)) }
        guard next.map({ earliest < $0 }) ?? true else { return nil }
        next = earliest
        return earliest
    }

    public mutating func reset() {
        lastRead = nil
        next = nil
    }
}
