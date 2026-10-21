import Foundation
import Testing
@testable import LiltCore

@Suite("Upcoming events")
struct UpcomingEventsTests {
    private let start = Date(timeIntervalSince1970: 2_000_000)

    private func event(_ id: String = "e1", start: Date?, allDay: Bool = false, declined: Bool = false,
                       link: VideoCallLink? = nil) -> CalendarEventFacts {
        CalendarEventFacts(id: id, title: "Design review", start: start, isAllDay: allDay, isDeclined: declined,
                           calendarTitle: "Work", color: ActivityColor(red: 1, green: 0.2, blue: 0.4), link: link)
    }

    @Test func showsTenMinutesBefore() {
        let e = event(start: start)
        #expect(UpcomingEvents.phase(of: e, at: start.addingTimeInterval(-601)) == nil)
        #expect(UpcomingEvents.phase(of: e, at: start.addingTimeInterval(-600)) == .upcoming)
        #expect(UpcomingEvents.phase(of: e, at: start.addingTimeInterval(-1)) == .upcoming)
        #expect(UpcomingEvents.phase(of: e, at: start) == .started)
    }

    @Test func endsFiveMinutesAfterTheStart() {
        let e = event(start: start)
        #expect(UpcomingEvents.phase(of: e, at: start.addingTimeInterval(299)) == .started)
        #expect(UpcomingEvents.phase(of: e, at: start.addingTimeInterval(300)) == nil)
        let activity = UpcomingEvents.activity(for: e, phase: .upcoming, now: start.addingTimeInterval(-600))
        #expect(activity?.expiresAt == start.addingTimeInterval(300))
    }

    @Test func skipsAllDayDeclinedAndUntimedEvents() {
        let during = start.addingTimeInterval(-60)
        #expect(UpcomingEvents.phase(of: event(start: start, allDay: true), at: during) == nil)
        #expect(UpcomingEvents.phase(of: event(start: start, declined: true), at: during) == nil)
        #expect(UpcomingEvents.phase(of: event(start: nil), at: during) == nil)
        #expect(UpcomingEvents.nextChange(in: [event(start: start, allDay: true), event(start: nil)], after: during) == nil)
    }

    @Test func theActivityCountsDownWithTheCalendarsColour() {
        let e = event(start: start)
        let activity = UpcomingEvents.activity(for: e, phase: .upcoming, now: start.addingTimeInterval(-300))
        guard case .generic(let content)? = activity?.content else { Issue.record("not generic"); return }
        #expect(activity?.id == "event:e1")
        #expect(activity?.source == "calendar")
        #expect(content.title == "Design review")
        #expect(content.countdownTo == start)
        #expect(content.accent == ActivityColor(red: 1, green: 0.2, blue: 0.4))
        #expect(content.subtitle?.hasSuffix("· Work") == true)
        #expect(content.actions.isEmpty)
        // Once it starts, there is nothing left to count down.
        let started = UpcomingEvents.activity(for: e, phase: .started, now: start)
        guard case .generic(let now)? = started?.content else { Issue.record("not generic"); return }
        #expect(now.countdownTo == nil)
        #expect(now.subtitle == "Now · Work")
    }

    @Test func aCallLinkAddsJoin() {
        let link = VideoCallLink(provider: .zoom, url: URL(string: "https://zoom.us/j/1")!)
        let activity = UpcomingEvents.activity(for: event(start: start, link: link), phase: .upcoming, now: start)
        #expect(activity?.peekAction == UpcomingEvents.joinAction)
    }

    @Test func wakesOnlyAtTheMomentsThatMatter() {
        let events = [event("a", start: start), event("b", start: start.addingTimeInterval(3600))]
        let early = start.addingTimeInterval(-3600)
        #expect(UpcomingEvents.nextChange(in: events, after: early) == start.addingTimeInterval(-600))
        #expect(UpcomingEvents.nextChange(in: events, after: start.addingTimeInterval(-600)) == start)
        #expect(UpcomingEvents.nextChange(in: events, after: start) == start.addingTimeInterval(300))
        #expect(UpcomingEvents.nextRefresh(in: events, after: early) == start.addingTimeInterval(-600))
    }

    @Test func neverRefreshesWithinAMinute() {
        let events = [event("a", start: start), event("b", start: start.addingTimeInterval(20))]
        let now = start.addingTimeInterval(-5)
        // The next change is 5 s away, but the next look waits a minute.
        #expect(UpcomingEvents.nextRefresh(in: events, after: now) == now.addingTimeInterval(60))
    }

    @Test func looksAgainBeforeTheReadAheadRunsOut() {
        let now = start
        let refresh = UpcomingEvents.nextRefresh(in: [], after: now)
        #expect(refresh == now.addingTimeInterval(UpcomingEvents.window - UpcomingEvents.lead))
        let far = event(start: now.addingTimeInterval(10 * 3600))
        #expect(UpcomingEvents.nextRefresh(in: [far], after: now) == refresh)
    }
}
