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
    /// How far ahead the source reads the calendar. It looks again before this runs out.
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

    /// The event's activity in `phase`; it removes itself five minutes after the start.
    public static func activity(for event: CalendarEventFacts, phase: Phase, now: Date) -> Activity? {
        guard let start = event.start else { return nil }
        let when = phase == .upcoming ? start.formatted(date: .omitted, time: .shortened) : "Now"
        let subtitle = [when, event.calendarTitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = GenericContent(title: title.isEmpty ? "Event" : title, subtitle: subtitle,
                                     symbol: event.link == nil ? "calendar" : "video.fill",
                                     countdownTo: phase == .upcoming ? start : nil, accent: event.color,
                                     actions: event.link == nil ? [] : [joinAction])
        return Activity(id: activityID(for: event), source: "calendar", priority: .active, content: .generic(content),
                        startedAt: now, expiresAt: start.addingTimeInterval(linger))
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
