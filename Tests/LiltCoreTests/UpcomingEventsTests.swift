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

    @Test func homeNamesTheNextEventOfToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let noon = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000)) + 12 * 3600
        let events = [event("late", start: noon + 7200), event("soon", start: noon + 600), event("now", start: noon - 60),
                      event("all day", start: noon + 60, allDay: true), event("declined", start: noon + 60, declined: true)]
        #expect(UpcomingEvents.next(in: events, after: noon, calendar: calendar)?.id == "soon")
        #expect(UpcomingEvents.next(in: [event("tomorrow", start: noon + 13 * 3600)], after: noon, calendar: calendar) == nil)
        // Twenty minutes away is soon, on whichever side of midnight.
        #expect(UpcomingEvents.next(in: [event("night", start: noon + 12 * 3600 + 600)], after: noon + 12 * 3600 - 600, calendar: calendar)?.id == "night")
    }

    @Test func aLookInTheMorningReadsTheWholeDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let midnight = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        #expect(UpcomingEvents.readsUntil(midnight + 9 * 3600, calendar: calendar) == midnight + 24 * 3600)
        #expect(UpcomingEvents.readsUntil(midnight + 23 * 3600, calendar: calendar) == midnight + 27 * 3600)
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

@Suite("Calendar refresh plan")
struct CalendarRefreshPlanTests {
    private let t0 = Date(timeIntervalSince1970: 3_000_000)

    private func event(startingIn seconds: TimeInterval, from date: Date) -> CalendarEventFacts {
        CalendarEventFacts(id: "e", title: "Standup", start: date.addingTimeInterval(seconds))
    }

    @Test func aBurstOfNotificationsReadsOnceAMinuteAfterTheLastRead() {
        var plan = CalendarRefreshPlan()
        _ = plan.read(at: t0, events: [])
        let firstMove = plan.changeNoticed(at: t0.addingTimeInterval(2))
        #expect(firstMove == t0.addingTimeInterval(60))
        // Every later notification, under a second or two seconds apart, leaves that read alone.
        for offset in stride(from: 2.5, through: 58, by: 0.5) {
            #expect(plan.changeNoticed(at: t0.addingTimeInterval(offset)) == nil)
        }
        #expect(plan.next == t0.addingTimeInterval(60))
    }

    @Test func aNotificationNeverPostponesADueMoment() {
        var plan = CalendarRefreshPlan()
        // Read at t0; an event shows at its ten-minute mark, 120 s from now.
        let due = plan.read(at: t0, events: [event(startingIn: 720, from: t0)])
        #expect(due == t0.addingTimeInterval(120))
        // A notification just before that moment leaves it where it is.
        #expect(plan.changeNoticed(at: t0.addingTimeInterval(119.5)) == nil)
        #expect(plan.next == due)
        // A flood may bring the read forward, but never moves it past the due moment.
        var flooded = CalendarRefreshPlan()
        _ = flooded.read(at: t0, events: [event(startingIn: 720, from: t0)])
        for offset in stride(from: 61.0, through: 119.9, by: 0.3) {
            _ = flooded.changeNoticed(at: t0.addingTimeInterval(offset))
            #expect(flooded.next.map { $0 <= due } == true)
        }
        #expect(flooded.next == t0.addingTimeInterval(62))
    }

    @Test func aNotificationBringsAFarReadForward() {
        var plan = CalendarRefreshPlan()
        let far = plan.read(at: t0, events: [])
        #expect(far > t0.addingTimeInterval(3600))
        // Shortly after the read: no sooner than a minute after it.
        #expect(plan.changeNoticed(at: t0.addingTimeInterval(10)) == t0.addingTimeInterval(60))
        // Long after the read: as soon as the burst settles.
        var later = CalendarRefreshPlan()
        _ = later.read(at: t0, events: [])
        #expect(later.changeNoticed(at: t0.addingTimeInterval(600)) == t0.addingTimeInterval(600 + CalendarRefreshPlan.settleDelay))
    }

    @Test func beforeAnyReadANotificationOnlySettles() {
        var plan = CalendarRefreshPlan()
        #expect(plan.changeNoticed(at: t0) == t0.addingTimeInterval(CalendarRefreshPlan.settleDelay))
        #expect(plan.changeNoticed(at: t0.addingTimeInterval(0.5)) == nil)
    }

    @Test func aClockSetBackDoesNotBlockReads() {
        var plan = CalendarRefreshPlan()
        _ = plan.read(at: t0, events: [])
        let earlier = t0.addingTimeInterval(-3600)
        #expect(plan.changeNoticed(at: earlier) == earlier.addingTimeInterval(60))
    }

    @Test func resetForgetsTheLastRead() {
        var plan = CalendarRefreshPlan()
        _ = plan.read(at: t0, events: [])
        plan.reset()
        #expect(plan.lastRead == nil)
        #expect(plan.next == nil)
        #expect(plan.changeNoticed(at: t0.addingTimeInterval(5)) == t0.addingTimeInterval(5 + CalendarRefreshPlan.settleDelay))
    }
}

@Suite("Event times")
struct EventTimeTests {
    @Test func theStartTimeFollowsTheTimeZoneAndLocale() throws {
        // 14:30 UTC.
        let midnight: TimeInterval = 1_799_971_200 // 2027-01-15 00:00 UTC
        let start = Date(timeIntervalSince1970: midnight + 52_200)
        let event = CalendarEventFacts(id: "e", title: "Review", start: start)
        func subtitle(_ zone: String, _ locale: String) throws -> String? {
            let activity = UpcomingEvents.activity(for: event, phase: .upcoming, now: start.addingTimeInterval(-300),
                                                   timeZone: try #require(TimeZone(identifier: zone)),
                                                   locale: Locale(identifier: locale))
            guard case .generic(let content)? = activity?.content else { return nil }
            return content.subtitle
        }
        let utc = try subtitle("UTC", "en_GB")
        let kolkata = try subtitle("Asia/Kolkata", "en_GB")
        #expect(utc == "14:30")
        #expect(kolkata == "20:00")
        let us = try #require(try subtitle("America/New_York", "en_US"))
        #expect(us.contains("9:30"))
        #expect(us.contains("AM"))
    }
}
