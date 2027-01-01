import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func activity(_ id: String, _ priority: ActivityPriority = .active, startedAt: Date = t0) -> Activity {
    Activity(id: ActivityID(id), source: "test", priority: priority,
             content: .generic(GenericContent(title: id, symbol: "star")), startedAt: startedAt)
}

/// The host view and the reducer together: tracking-area callbacks go through a
/// `PointerTracker` and its events into the reducer, the way `IslandHostView` wires them.
/// Time is in seconds from `t0`.
private struct HoverRig {
    var model = IslandModel()
    var tracker = PointerTracker(restDuration: IslandBehavior().hoverDelay)
    /// The id of the tracking area AppKit currently has installed.
    var area: UInt64 = 0
    var pending: [TimerSlot: (timer: TimerToken, delay: TimeInterval)] = [:]
    var time: TimeInterval = 0
    var x = 0.0, y = 0.0

    var now: Date { t0.addingTimeInterval(time) }

    init() {
        area = tracker.newArea()
    }

    mutating func deliver(_ event: IslandEvent?) {
        if let event { send(event) }
    }

    mutating func send(_ event: IslandEvent) {
        for effect in model.reduce(event, now: now) {
            switch effect {
            case .schedule(let timer, let delay): pending[timer.slot] = (timer, delay)
            case .cancel(let slot): pending[slot] = nil
            default: break
            }
        }
    }

    mutating func fire(_ slot: TimerSlot) {
        guard let entry = pending.removeValue(forKey: slot) else {
            Issue.record("no pending timer for \(slot)")
            return
        }
        send(.timerFired(entry.timer))
    }

    mutating func enter() {
        deliver(tracker.entered(area: area, x: x, y: y, at: time))
    }

    mutating func exit() {
        deliver(tracker.exited(area: area, at: time))
    }

    /// The island's rectangle changed and the host replaced the tracking area; the pointer
    /// is now inside the new one or not. AppKit may send nothing else.
    mutating func replaceArea(pointerInside: Bool) {
        area = tracker.newArea()
        deliver(tracker.reconcile(on: pointerInside ? .inside : .outside, x: x, y: y, at: time, reducer: model.pointer))
    }

    /// Moves at a steady speed (points per second) for a while, sampling at 120 Hz.
    mutating func move(speed: Double, for duration: TimeInterval) {
        let step = 1.0 / 120
        var elapsed = 0.0
        while elapsed < duration - 1e-9 {
            time += step
            elapsed += step
            x += speed * step
            deliver(tracker.moved(x: x, y: y, at: time))
        }
    }

    /// The pointer stays still; the host's check at the deadline is the only thing that runs.
    mutating func wait(_ duration: TimeInterval) {
        let end = time + duration
        if let deadline = tracker.deadline, deadline <= end {
            time = deadline
            deliver(tracker.check(at: time))
        }
        time = end
    }
}

@Suite("Hover intent")
struct HoverIntentTests {
    @Test func aWithdrawnRestLeavesRoomForAnotherInTheSameSlowMovement() {
        var intent = HoverIntent(restDuration: 0.35)
        intent.enter(x: 0, y: 0, at: 0)
        var rests: [TimeInterval] = []
        for i in 1...120 where intent.move(x: Double(i) * 40 / 120, y: 0, at: Double(i) / 120) {
            rests.append(Double(i) / 120)
            if rests.count == 1 { intent.withdrawRest() }
        }
        #expect(rests.count == 2)
    }

    /// A pointer that stopped where its rest was withdrawn does not rest again until it moves.
    @Test func aWithdrawnRestDoesNotRepeatWithoutMovement() {
        var intent = HoverIntent(restDuration: 0.35)
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 1, y: 0, at: 0.1)
        let rested = intent.check(at: 0.5)
        #expect(rested)
        intent.withdrawRest()
        #expect(intent.deadline == nil)
        let restedAgain = intent.check(at: 5)
        #expect(!restedAgain)
    }

    @Test func slowMovementThenStillnessRests() {
        var intent = HoverIntent(restDuration: 0.35)
        var rested = false
        intent.enter(x: 0, y: 0, at: 0)
        #expect(intent.deadline == nil)
        rested = intent.move(x: 4, y: 0, at: 0.1)
        #expect(!rested)
        #expect(intent.deadline == 0.1 + 0.35)
        rested = intent.check(at: 0.44)
        #expect(!rested)
        rested = intent.check(at: 0.45)
        #expect(rested)
        // Once per rest.
        rested = intent.check(at: 1)
        #expect(!rested)
        #expect(intent.deadline == nil)
    }

    @Test func slowMovementThatKeepsGoingAlsoRests() {
        var intent = HoverIntent(restDuration: 0.35)
        intent.enter(x: 0, y: 0, at: 0)
        var rested: Double?
        for i in 1...60 {
            let t = Double(i) / 120
            // 60 pt/s, under the limit.
            if intent.move(x: 60 * t, y: 0, at: t) { rested = t; break }
        }
        #expect(rested != nil)
        #expect(abs((rested ?? 0) - (1.0 / 120 + 0.35)) < 1.0 / 120 + 1e-9)
    }

    @Test func fastMovementRestartsTheClock() {
        var intent = HoverIntent(restDuration: 0.35)
        var rested = false
        intent.enter(x: 0, y: 0, at: 0)
        var t = 0.0
        for _ in 0..<48 {
            t += 1.0 / 120
            // 600 pt/s for 0.4 s: longer than the delay, but never a rest.
            rested = intent.move(x: 600 * t, y: 0, at: t)
            #expect(!rested)
        }
        rested = intent.check(at: t + 0.34)
        #expect(!rested)
        rested = intent.check(at: t + 0.35)
        #expect(rested)
    }

    @Test func aStillPointerNeverRests() {
        var intent = HoverIntent(restDuration: 0.35)
        var rested = false
        intent.enter(x: 10, y: 10, at: 0)
        #expect(intent.deadline == nil)
        rested = intent.check(at: 60)
        #expect(!rested)
        // A sample that did not move is not movement.
        rested = intent.move(x: 10, y: 10, at: 61)
        #expect(!rested)
        rested = intent.check(at: 62)
        #expect(!rested)
    }

    @Test func aSingleJitteryEventIsNotFast() {
        var intent = HoverIntent(restDuration: 0.35)
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 1, y: 0, at: 0.1)
        let deadline = intent.deadline
        // 3 pt in 8 ms reads as 375 pt/s alone, but is small over the speed window.
        _ = intent.move(x: 4, y: 0, at: 0.108)
        #expect(intent.deadline == deadline)
    }

    @Test func fastMovementAfterARestArmsItAgain() {
        var intent = HoverIntent(restDuration: 0.35)
        var rested = false
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 2, y: 0, at: 0.1)
        rested = intent.check(at: 0.5)
        #expect(rested)
        _ = intent.move(x: 80, y: 0, at: 0.52)
        #expect(intent.deadline == 0.52 + 0.35)
        rested = intent.check(at: 0.87)
        #expect(rested)
    }

    @Test func movementAfterAPauseArmsANewRest() {
        var intent = HoverIntent(restDuration: 0.35)
        var rested = false
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 2, y: 0, at: 0.1)
        rested = intent.check(at: 0.45)
        #expect(rested)
        // Slow movement after a long pause: before, this read as part of the old rest and never fired again.
        rested = intent.move(x: 4, y: 0, at: 3)
        #expect(!rested)
        #expect(intent.deadline == 3 + 0.35)
        rested = intent.check(at: 3.35)
        #expect(rested)
    }

    /// A finger that lies on the trackpad moves the pointer a point now and then. That is a rest.
    @Test func aPointerThatCreepsRests() {
        for interval in [0.05, 0.2, 0.3] {
            var intent = HoverIntent(restDuration: 0.35)
            intent.enter(x: 0, y: 0, at: 0)
            // The first point starts the rest, and it is seen at the latest one point after it is over.
            let seen = (1...20).first { intent.move(x: Double($0), y: 0, at: Double($0) * interval) }
            #expect(Double(seen ?? .max) * interval <= interval + 0.35 + interval, "a point every \(interval) s")
        }
    }

    @Test func aJumpAfterAPauseRestartsTheSpeedSegment() {
        var intent = HoverIntent(restDuration: 0.35)
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 2, y: 0, at: 0.1)
        // 1 s idle, then fast movement (600 pt/s). Measured over the gap it would read as slow.
        var t = 1.1
        _ = intent.move(x: 40, y: 0, at: t)
        for _ in 0..<12 {
            t += 1.0 / 120
            _ = intent.move(x: 40 + 600 * (t - 1.1), y: 0, at: t)
        }
        #expect(abs((intent.deadline ?? 0) - (t + 0.35)) < 1e-9)
    }

    @Test func leavingForgetsEverything() {
        var intent = HoverIntent(restDuration: 0.35)
        var rested = false
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 2, y: 0, at: 0.1)
        intent.exit()
        #expect(!intent.isTracking)
        #expect(intent.deadline == nil)
        rested = intent.check(at: 5)
        #expect(!rested)
    }
}

@Suite("Deliberate hover")
struct DeliberateHoverTests {
    @Test func thePointerRestsAndTheIslandOpens() {
        var p = HoverRig()
        p.enter()
        #expect(p.model.isBreathing)
        p.move(speed: 400, for: 0.1)
        p.move(speed: 30, for: 0.1)
        #expect(!p.model.isExpanded)
        p.wait(0.3)
        #expect(p.model.expansion == .expanded(page: .home, origin: .hover))
    }

    /// Arriving and clicking is one gesture. It opens the island and leaves it open whether the
    /// click lands before, just after or well after the hover delay (0.35 s) has passed.
    @Test(arguments: [0.2, 0.34, 0.36, 0.5, 0.9])
    func arrivingAndClickingOpensTheIsland(pressedAfter: TimeInterval) {
        var p = HoverRig()
        p.enter()
        p.move(speed: 40, for: 0.05)
        p.wait(pressedAfter - 0.05)
        p.send(.clicked)
        #expect(p.model.expansion == .expanded(page: .home, origin: .click))
        // A hover delay that was still running when the click landed changes nothing.
        p.wait(2)
        #expect(p.model.expansion == .expanded(page: .home, origin: .click))
    }

    @Test func thePointerMovesFastAndTheIslandStaysClosed() {
        var p = HoverRig()
        p.enter()
        p.move(speed: 500, for: 1.5)
        #expect(!p.model.isExpanded)
        #expect(p.model.isBreathing)
        p.exit()
        p.wait(2)
        #expect(!p.model.isExpanded)
    }

    @Test func passingOverTheNotchDoesNotOpenIt() {
        var p = HoverRig()
        p.enter()
        p.move(speed: 300, for: 0.2)
        p.exit()
        p.wait(1)
        #expect(!p.model.isExpanded)
        #expect(!p.model.isBreathing)
    }

    /// A fast hand can bring the pointer from the middle of the screen to its edge between two reports. The one that it
    /// is on the island is then the only one, and it says that the pointer moved.
    @Test func aPointerThrownOntoTheNotchOpensTheIslandWithoutAnotherMovement() {
        var p = HoverRig()
        p.enter()
        p.wait(0.3)
        #expect(!p.model.isExpanded)
        p.wait(0.1)
        #expect(p.model.expansion == .expanded(page: .home, origin: .hover))
    }

    /// A window that comes over the island and goes again makes AppKit report the pointer gone and back. The island
    /// is smaller without the pointer, so the host looks where it is.
    @Test func aPointerThatWasOnlyCoveredHasNotMoved() {
        var p = HoverRig()
        p.enter()
        p.move(speed: 40, for: 0.1)
        p.exit()
        p.replaceArea(pointerInside: true)
        p.enter()
        p.wait(5)
        #expect(!p.model.isExpanded)
        p.move(speed: 40, for: 0.05)
        p.wait(0.4)
        #expect(p.model.isExpanded)
    }

    @Test func theIslandGrowsUnderAStillPointerAndStaysClosed() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: true))
        // The peek grew under the pointer: the host finds it there, and AppKit reports an entry, but it never moved.
        p.replaceArea(pointerInside: true)
        p.enter()
        p.wait(5)
        #expect(!p.model.isExpanded)
        p.replaceArea(pointerInside: false)
        p.fire(.peek)
        // The same for a HUD, and for the plain compact island.
        p.send(.hud(HUDState(kind: .volume, level: 0.4)))
        p.replaceArea(pointerInside: true)
        p.enter()
        p.wait(5)
        #expect(!p.model.isExpanded)
        p.replaceArea(pointerInside: false)
        p.fire(.hud)
        p.replaceArea(pointerInside: true)
        p.enter()
        p.wait(5)
        #expect(!p.model.isExpanded)
        // Moving, then resting, opens it.
        p.move(speed: 40, for: 0.05)
        p.wait(0.4)
        #expect(p.model.isExpanded)
    }

    @Test func movingThroughAPeekHoldsItAndLeavingRestartsItsTimer() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: true))
        #expect(p.pending[.peek] != nil)
        p.enter()
        #expect(p.pending[.peek] == nil)
        p.move(speed: 400, for: 0.6)
        // Held, not opened.
        #expect(p.model.presentation.kind == .peek)
        #expect(!p.model.isExpanded)
        p.exit()
        #expect(p.pending[.peek]?.delay == p.model.behavior.peekDuration)
        #expect(p.model.presentation.kind == .peek)
        p.fire(.peek)
        #expect(p.model.presentation.kind == .compact)
    }

    @Test func restingOnAPeekOpensThePageItCameFrom() {
        var p = HoverRig()
        p.send(.upsert(activity("a"), alert: false))
        p.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        // Home was the last page and "b" ranks first; the peek is about "a".
        p.send(.command(.expand))
        p.send(.selectPage(.home))
        p.send(.command(.collapse))
        p.send(.upsert(activity("a"), alert: true))
        p.enter()
        p.move(speed: 400, for: 0.1)
        p.move(speed: 40, for: 0.1)
        #expect(p.model.presentation.kind == .peek)
        p.wait(0.3)
        #expect(p.model.expansion == .expanded(page: .activity("a"), origin: .hover))
        #expect(p.model.peek == nil)
        #expect(p.pending[.peek] == nil)
    }

    /// The pointer was on its way to rest when the peek appeared: it still came to rest there.
    @Test func aPeekThatArrivesDuringTheHoverDelayOpensOnItsPage() {
        var p = HoverRig()
        p.enter()
        p.move(speed: 40, for: 0.1)
        p.send(.upsert(activity("music"), alert: true))
        p.replaceArea(pointerInside: true)
        #expect(p.model.presentation.kind == .peek)
        p.wait(0.3)
        #expect(p.model.expansion == .expanded(page: .activity("music"), origin: .hover))
    }

    @Test func aHUDOverAPeekIsHeldAndNotOpened() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: true))
        p.send(.hud(HUDState(kind: .volume, level: 0.4)))
        p.enter()
        p.move(speed: 40, for: 0.1)
        p.wait(3)
        #expect(p.model.presentation.kind == .hud)
        #expect(!p.model.isExpanded)
    }

    /// Closing the island under the pointer holds for a peek too, until the pointer comes back.
    @Test func aPeekUnderAPointerThatJustClosedTheIslandStaysClosed() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.send(.clicked)
        p.send(.upsert(activity("music"), alert: true))
        p.move(speed: 40, for: 0.1)
        p.wait(3)
        #expect(p.model.presentation.kind == .peek)
        p.exit()
        p.enter()
        p.move(speed: 40, for: 0.1)
        p.wait(0.4)
        #expect(p.model.expansion == .expanded(page: .activity("music"), origin: .hover))
    }

    @Test func aClickStillOpensAHeldPeek() {
        var p = HoverRig()
        p.send(.upsert(activity("a"), alert: false))
        p.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        p.send(.upsert(activity("a"), alert: true))
        p.enter()
        p.send(.clicked)
        #expect(p.model.expansion == .expanded(page: .activity("a"), origin: .click))
    }

    @Test func hoveringAHUDHoldsItAndLeavingRestartsItsTimer() {
        var p = HoverRig()
        p.send(.hud(HUDState(kind: .volume, level: 0.4)))
        p.enter()
        #expect(p.pending[.hud] == nil)
        // Changes while held stay held.
        p.send(.hud(HUDState(kind: .volume, level: 0.5)))
        #expect(p.pending[.hud] == nil)
        p.move(speed: 40, for: 0.1)
        p.wait(3)
        #expect(p.model.presentation == .hud(HUDState(kind: .volume, level: 0.5)))
        p.exit()
        #expect(p.pending[.hud]?.delay == p.model.behavior.hudDuration)
        p.fire(.hud)
        #expect(p.model.presentation == .dormant)
    }

    @Test func aRestRejectedForAHUDCanOpenAfterAPause() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: false))
        p.send(.hud(HUDState(kind: .volume, level: 0.4)))
        p.enter()
        p.move(speed: 40, for: 0.1)
        p.wait(0.5)
        // The rest fired, but a HUD was showing, so it only held the HUD.
        #expect(p.model.presentation.kind == .hud)
        p.send(.swipe(.up))
        #expect(p.model.presentation.kind == .compact)
        p.wait(2)
        #expect(!p.model.isExpanded)
        p.move(speed: 40, for: 0.05)
        p.wait(0.4)
        #expect(p.model.expansion == .expanded(page: .activity("music"), origin: .hover))
    }

    @Test func aPeekThatArrivesUnderThePointerIsHeld() {
        var p = HoverRig()
        p.enter()
        p.send(.upsert(activity("music"), alert: true))
        #expect(p.model.presentation.kind == .peek)
        #expect(p.pending[.peek] == nil)
        p.exit()
        #expect(p.pending[.peek] != nil)
    }
}

@Suite("Page memory")
struct PageMemoryTests {
    private func twoActivities() -> HoverRig {
        var p = HoverRig()
        p.send(.upsert(activity("a"), alert: false))
        p.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        return p
    }

    @Test func reopensOnTheLastPageWithinFiveMinutes() {
        var p = twoActivities()
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("b"))
        p.send(.selectPage(.activity("a")))
        p.send(.clicked)
        p.time += 4 * 60 + 59
        p.send(.command(.expand))
        #expect(p.model.expansion == .expanded(page: .activity("a"), origin: .command))
        p.send(.selectPage(.home))
        p.send(.escape)
        p.time += 10
        p.send(.swipe(.down))
        #expect(p.model.expansion.page == .home)
    }

    @Test func forgetsThePageAfterFiveMinutes() {
        var p = twoActivities()
        p.send(.clicked)
        p.send(.selectPage(.home))
        p.send(.clicked)
        p.time += 5 * 60
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("b"))
    }

    @Test func forgetsAPageThatNoLongerExists() {
        var p = twoActivities()
        p.send(.clicked)
        p.send(.selectPage(.activity("a")))
        p.send(.clicked)
        p.send(.end("a"))
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("b"))
    }

    @Test func aPeekStillOpensOnThePeekedActivity() {
        var p = twoActivities()
        p.send(.clicked)
        p.send(.selectPage(.home))
        p.send(.clicked)
        p.send(.upsert(activity("a"), alert: true))
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("a"))
    }

    @Test func closingByTimerAlsoRemembers() {
        var p = twoActivities()
        p.enter()
        p.send(.clicked)
        p.send(.selectPage(.activity("a")))
        p.exit()
        p.fire(.collapse)
        #expect(!p.model.isExpanded)
        p.time += 60
        p.send(.command(.toggle))
        #expect(p.model.expansion.page == .activity("a"))
    }

    @Test func aClockThatWentBackwardsExpiresTheMemory() {
        var p = twoActivities()
        p.time = 1_000
        p.send(.clicked)
        p.send(.selectPage(.home))
        p.send(.clicked)
        // The clock jumps back an hour: the interval since closing is negative.
        p.time = 1_000 - 3_600
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("b"))
    }

    @Test func theDropZoneIsNotRemembered() {
        var p = twoActivities()
        p.send(.dragEntered)
        p.send(.escape)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("b"))
    }
}

/// What is live beats page memory: an activity that started or alerted while the island was
/// closed is what the next open shows.
@Suite("Opening on what is new")
struct OpeningPageTests {
    /// "a" and "b" are live, "b" ranks first, and the user left the island on Home.
    private func closedOnHome() -> HoverRig {
        var p = HoverRig()
        p.send(.upsert(activity("a"), alert: false))
        p.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        p.send(.clicked)
        p.send(.selectPage(.home))
        p.send(.clicked)
        return p
    }

    private func shelf(_ names: [String]) -> Activity {
        Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                 content: .shelf(ShelfContent(items: names.map { ShelfItem(path: "/tmp/\($0)", name: $0, isDirectory: false) })),
                 startedAt: t0)
    }

    /// The report: hover with nothing playing, start a player, let the peek end, hover again.
    @Test func musicThatStartedSinceBeatsTheRememberedHome() {
        var p = HoverRig()
        p.send(.clicked)
        #expect(p.model.expansion.page == .home)
        p.send(.clicked)
        p.send(.upsert(activity("music"), alert: true))
        p.fire(.peek)
        p.time += 10
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("music"))
    }

    @Test func anAlertFromALiveActivityIsNew() {
        // A new track, or a timer that finished, updates an activity that was already there.
        var p = closedOnHome()
        p.send(.upsert(activity("a"), alert: true))
        p.fire(.peek)
        p.send(.command(.expand))
        #expect(p.model.expansion.page == .activity("a"))
    }

    @Test func aStartWithoutAPeekIsNew() {
        // Track peeks can be off, and a script can ask for none.
        var p = closedOnHome()
        p.send(.upsert(activity("music"), alert: false))
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("music"))
    }

    @Test func aQuietUpdateIsNotNew() {
        var p = closedOnHome()
        p.send(.upsert(activity("a"), alert: false))
        p.send(.clicked)
        #expect(p.model.expansion.page == .home)
    }

    @Test func theUsualRankingPicksAmongSeveralNewOnes() {
        var p = closedOnHome()
        p.send(.upsert(activity("timer", startedAt: t0.addingTimeInterval(2)), alert: true))
        p.send(.upsert(activity("drive", startedAt: t0.addingTimeInterval(3)), alert: true))
        p.send(.upsert(activity("battery", .ambient, startedAt: t0.addingTimeInterval(4)), alert: true))
        p.fire(.peek)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("drive"))
    }

    @Test func openingClearsWhatWasNew() {
        var p = closedOnHome()
        p.send(.upsert(activity("timer"), alert: true))
        p.fire(.peek)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("timer"))
        p.send(.selectPage(.activity("a")))
        p.send(.clicked)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("a"))
    }

    @Test func aStartWhileTheIslandIsOpenIsNotNew() {
        var p = closedOnHome()
        p.send(.clicked)
        p.send(.upsert(activity("timer"), alert: true))
        p.send(.clicked)
        p.send(.clicked)
        #expect(p.model.expansion.page == .home)
    }

    @Test func somethingNewThatHasEndedLeavesPageMemoryInCharge() {
        var p = closedOnHome()
        p.send(.upsert(activity("battery"), alert: true))
        p.send(.end("battery"))
        p.send(.clicked)
        #expect(p.model.expansion.page == .home)
    }

    @Test func whatHappenedInFullscreenIsNewAfterwards() {
        var p = closedOnHome()
        p.send(.suppress(.fullscreen, true))
        p.send(.upsert(activity("timer"), alert: true))
        p.send(.suppress(.fullscreen, false))
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("timer"))
    }

    @Test func theShelfComingBackIsNotNew() {
        // At launch, or when a file check finds the shelf's volume again, the shelf starts quietly.
        var p = closedOnHome()
        p.send(.upsert(shelf(["a.pdf"]), alert: false))
        p.send(.upsert(shelf(["a.pdf", "b.pdf"]), alert: false))
        p.send(.clicked)
        #expect(p.model.expansion.page == .home)
    }

    @Test func aBackgroundScriptThatAsksForAPeekIsNew() {
        var p = closedOnHome()
        p.send(.upsert(activity("backup", .background), alert: true))
        p.fire(.peek)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("backup"))
    }

    /// Music stops while its page is open, so the island goes Home by itself. Music comes back
    /// before the island closes. The next open is music, not the Home nobody chose.
    @Test func aPageTheIslandFellBackToIsNotRemembered() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: false))
        p.send(.clicked)
        p.send(.end("music"))
        #expect(p.model.expansion.page == .home)
        p.send(.upsert(activity("music"), alert: true))
        p.send(.clicked)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("music"))
    }

    @Test func homeShownBecauseNothingWasLiveIsNotRemembered() {
        var p = HoverRig()
        p.send(.clicked)
        p.send(.upsert(activity("music"), alert: true))
        #expect(p.model.expansion.page == .home)
        p.send(.clicked)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("music"))
    }

    @Test func aFallbackThatTheUserThenPicksIsRemembered() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: false))
        p.send(.clicked)
        p.send(.end("music"))
        p.send(.selectPage(.home))
        p.send(.upsert(activity("music"), alert: true))
        p.send(.clicked)
        p.send(.clicked)
        #expect(p.model.expansion.page == .home)
    }

    @Test func aDragThatDropsNothingChangesNeitherMemoryNorWhatIsNew() {
        // A drag near the notch opens the drop zone by itself and then shows the shelf as it closes.
        func passingDrag(_ p: inout HoverRig) {
            p.send(.dragEntered)
            p.send(.dragExited)
            p.fire(.collapse)
        }
        var remembered = closedOnHome()
        remembered.send(.upsert(shelf(["a.pdf"]), alert: false))
        passingDrag(&remembered)
        remembered.send(.clicked)
        #expect(remembered.model.expansion.page == .home)

        var new = closedOnHome()
        new.send(.upsert(shelf(["a.pdf"]), alert: false))
        new.send(.upsert(activity("timer"), alert: true))
        passingDrag(&new)
        new.send(.clicked)
        #expect(new.model.expansion.page == .activity("timer"))
    }

    @Test func theShelfIsRememberedAfterADrop() {
        var p = closedOnHome()
        p.send(.upsert(activity("timer"), alert: true))
        p.send(.dragEntered)
        p.send(.upsert(shelf(["a.pdf"]), alert: false))
        p.send(.dropped)
        p.fire(.collapse)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity(IslandModel.shelfID))
    }
}

@Suite("Tracking area replacement")
struct TrackingAreaTests {
    @Test func aHeldPeekThatShrinksAwayReleasesThePointer() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: true))
        p.replaceArea(pointerInside: true)
        p.wait(1)
        #expect(p.model.presentation.kind == .peek)
        // The activity ends; the island shrinks to dormant, away from the still pointer, and
        // AppKit reports no exit. Only the reconcile after the area is replaced says so.
        p.send(.end("music"))
        p.replaceArea(pointerInside: false)
        #expect(p.model.pointer == .outside)
        #expect(!p.model.isBreathing)
        #expect(p.tracker.deadline == nil)
        // A later HUD is not held by a pointer that is gone.
        p.send(.hud(HUDState(kind: .volume, level: 0.3)))
        #expect(p.pending[.hud] != nil)
    }

    @Test func aPendingRestCannotOpenAfterTheIslandShrinksAway() {
        var p = HoverRig()
        p.enter()
        p.move(speed: 40, for: 0.1)
        #expect(p.tracker.deadline != nil)
        p.replaceArea(pointerInside: false)
        #expect(p.tracker.deadline == nil)
        p.wait(2)
        p.deliver(p.tracker.check(at: p.time))
        #expect(!p.model.isExpanded)
        // Even a rest reported late, by a check already in flight, finds nobody there.
        p.send(.pointerRested)
        #expect(!p.model.isExpanded)
    }

    @Test func eventsFromAReplacedAreaAreIgnored() {
        var p = HoverRig()
        p.enter()
        let old = p.area
        p.replaceArea(pointerInside: true)
        #expect(p.model.pointer == .inside)
        // The old area's exit arrives after the new one is installed.
        #expect(p.tracker.exited(area: old, at: p.time) == nil)
        #expect(p.tracker.entered(area: old, x: 0, y: 0, at: p.time) == nil)
        #expect(p.model.pointer == .inside)
        p.exit()
        #expect(p.model.pointer == .outside)
    }

    @Test func growingUnderAStillPointerIsRecordedWithoutMovement() {
        var p = HoverRig()
        // The pointer sits just below the dormant island; a peek grows under it.
        p.send(.upsert(activity("music"), alert: true))
        p.replaceArea(pointerInside: true)
        #expect(p.model.pointer == .inside)
        #expect(p.pending[.peek] == nil)
        #expect(p.tracker.deadline == nil)
        // AppKit's own "entered" for the new area changes nothing.
        p.enter()
        p.wait(5)
        #expect(p.model.presentation.kind == .peek)
        // Once the pointer moves and rests, the peek opens.
        p.move(speed: 40, for: 0.05)
        p.wait(0.4)
        #expect(p.model.expansion == .expanded(page: .activity("music"), origin: .hover))
    }

    @Test func movementQueuedBeforeAReconcileIsDropped() {
        var tracker = PointerTracker(restDuration: 0.35)
        _ = tracker.reconcile(on: .inside, x: 10, y: 0, at: 10, reducer: .outside)
        // A callback AppKit queued before the measurement, with an older position.
        #expect(tracker.moved(x: 9, y: 0, at: 9.99) == nil)
        #expect(tracker.deadline == nil)
        #expect(tracker.check(at: 20) == nil)
    }

    @Test func movementAfterAReconcileStillCounts() {
        var tracker = PointerTracker(restDuration: 0.35)
        _ = tracker.reconcile(on: .inside, x: 10, y: 0, at: 10, reducer: .outside)
        #expect(tracker.moved(x: 11, y: 0, at: 10.02) == nil)
        #expect(tracker.deadline == 10.02 + 0.35)
        #expect(tracker.check(at: 10.37) == .pointerRested)
    }

    @Test func movementStampedAtTheBoundaryCounts() {
        // The host reads the time before the position, so a move made between the two reads
        // carries a stamp at or after the boundary and must not be dropped.
        var tracker = PointerTracker(restDuration: 0.35)
        _ = tracker.reconcile(on: .inside, x: 10, y: 0, at: 10, reducer: .outside)
        #expect(tracker.reconciledAt == 10)
        #expect(tracker.moved(x: 11, y: 0, at: 10) == nil)
        #expect(tracker.deadline == 10 + 0.35)
    }

    @Test func anEarlierReconcileKeepsTheBoundary() {
        var tracker = PointerTracker(restDuration: 0.35)
        _ = tracker.reconcile(on: .inside, x: 10, y: 0, at: 10, reducer: .outside)
        _ = tracker.reconcile(on: .inside, x: 10, y: 0, at: 9, reducer: .inside)
        #expect(tracker.reconciledAt == 10)
        #expect(tracker.moved(x: 11, y: 0, at: 9.5) == nil)
        #expect(tracker.deadline == nil)
    }

    @Test func aStaleEnterQueuedBeforeAReconcileIsDropped() {
        var p = HoverRig()
        p.time = 10
        p.enter()
        // The island shrank away; reconciling measured the pointer outside at t = 10.5.
        p.time = 10.5
        p.replaceArea(pointerInside: false)
        #expect(p.model.pointer == .outside)
        // AppKit then delivers an enter for the new area that it stamped at t = 10.4.
        #expect(p.tracker.entered(area: p.area, x: 0, y: 0, at: 10.4) == nil)
        #expect(!p.tracker.intent.isTracking)
        #expect(p.model.pointer == .outside)
    }

    @Test func anEnterStampedAfterAReconcileCounts() {
        var p = HoverRig()
        p.time = 10
        p.replaceArea(pointerInside: false)
        let event = p.tracker.entered(area: p.area, x: 0, y: 0, at: 10.1)
        #expect(event == .pointerEntered)
        p.deliver(event)
        #expect(p.model.pointer == .inside)
        #expect(p.tracker.intent.isTracking)
    }

    @Test func aStaleExitQueuedBeforeAReconcileIsDropped() {
        var p = HoverRig()
        p.time = 10
        p.replaceArea(pointerInside: true)
        #expect(p.model.pointer == .inside)
        #expect(p.tracker.exited(area: p.area, at: 9.9) == nil)
        #expect(p.tracker.intent.isTracking)
        // An exit after the boundary still counts.
        #expect(p.tracker.exited(area: p.area, at: 10.2) == .pointerExited)
    }

    @Test func reconcilingAgreesWithTheReducerSendsNothing() {
        var tracker = PointerTracker(restDuration: 0.35)
        #expect(tracker.reconcile(on: .outside, x: 0, y: 0, at: 0, reducer: .outside) == nil)
        #expect(tracker.reconcile(on: .inside, x: 0, y: 0, at: 0, reducer: .inside) == nil)
        #expect(tracker.intent.isTracking)
        #expect(tracker.deadline == nil)
    }
}

@Suite("Page menu")
struct PageMenuTests {
    @Test func theOverflowMenuHoldsTheIslandOpen() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.send(.menuTracking(true))
        // Reaching a menu row takes the pointer off the island.
        p.exit()
        #expect(p.pending[.collapse] == nil)
        p.send(.clickedOutside)
        p.send(.escape)
        #expect(p.model.isExpanded)
    }

    /// The tester's case: four activities, Now Playing and Home; "Building Lilt" is chosen from the
    /// More pages menu, which hangs outside the island, so the pointer is away when it closes.
    @Test func choosingAPageFromTheOverflowShowsItAndKeepsTheIslandOpen() {
        var p = HoverRig()
        for id in ["timer", "pizza", "download", "build"] {
            p.send(.upsert(Activity(id: ActivityID(id), source: "test", priority: .active,
                                    content: .generic(GenericContent(title: id, symbol: "star")), startedAt: t0), alert: false))
        }
        p.enter()
        p.send(.clicked)
        p.send(.menuTracking(true))
        p.exit()
        p.send(.selectPage(.activity("build")))
        // The host reconciles (the pointer is beside the island, over where the menu was), then reports the close.
        p.replaceArea(pointerInside: false)
        p.send(.menuTracking(false))
        #expect(p.model.expansion.page == .activity("build"))
        #expect(p.model.isHeldAfterMenu)
        #expect(p.pending[.collapse] == nil)
        // Nothing closes it while the pointer stays away, however long.
        p.wait(30)
        #expect(p.model.isExpanded)
        #expect(p.model.expansion.page == .activity("build"))
        // Coming back and leaving again is a real exit: the usual collapse delay applies.
        p.enter()
        #expect(!p.model.isHeldAfterMenu)
        p.exit()
        #expect(p.pending[.collapse]?.delay == p.model.behavior.collapseDelay)
        p.fire(.collapse)
        #expect(!p.model.isExpanded)
    }

    @Test func anExitReportedOnlyAfterTheMenuDoesNotCloseIt() {
        // AppKit delivered no exit while the menu tracked; the reconcile after it finds the pointer outside.
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.send(.menuTracking(true))
        p.send(.selectPage(.home))
        p.replaceArea(pointerInside: false)
        #expect(p.model.pointer == .outside)
        p.send(.menuTracking(false))
        #expect(p.pending[.collapse] == nil)
        #expect(p.model.isExpanded)
        // The exit AppKit queued during the menu arrives late, stamped before the reconcile: dropped.
        #expect(p.tracker.exited(area: p.area, at: p.time - 0.1) == nil)
        #expect(p.model.isExpanded)
    }

    @Test func closingTheMenuWithoutAChoiceLeavesTheIslandOpen() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        let page = p.model.expansion.page
        p.send(.menuTracking(true))
        p.exit()
        p.replaceArea(pointerInside: false)
        p.send(.menuTracking(false))
        #expect(p.model.isExpanded)
        #expect(p.model.expansion.page == page)
        #expect(p.pending[.collapse] == nil)
    }

    @Test func aNormalCloseStillWorksAfterTheMenu() {
        for close in [IslandEvent.clickedOutside, .escape, .swipe(.up), .command(.collapse), .clicked] {
            var p = HoverRig()
            p.enter()
            p.send(.clicked)
            p.send(.menuTracking(true))
            p.exit()
            p.replaceArea(pointerInside: false)
            p.send(.menuTracking(false))
            p.send(close)
            #expect(!p.model.isExpanded, "\(close)")
            #expect(!p.model.isHeldAfterMenu, "\(close)")
        }
    }

    @Test func aCollapseScheduledBeforeTheMenuCannotFireDuringIt() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.exit()
        let stale = p.pending[.collapse]!.timer
        p.send(.menuTracking(true))
        p.send(.timerFired(stale))
        #expect(p.model.isExpanded)
    }

    @Test func closingTheMenuOverTheIslandKeepsItOpen() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.send(.menuTracking(true))
        p.exit()
        // The host reconciles the pointer as soon as the menu closes, then reports the close.
        p.replaceArea(pointerInside: true)
        p.send(.menuTracking(false))
        #expect(p.pending[.collapse] == nil)
        #expect(p.model.isExpanded)
        #expect(!p.model.isHeldAfterMenu)
        // The pointer was on the island when the menu closed, so leaving it closes as usual.
        p.exit()
        #expect(p.pending[.collapse] != nil)
    }
}

@Suite("Right-click menu")
struct RightClickMenuTests {
    /// The host reconciles, then sends `menuTracking(false)`. Reaching a row takes the pointer
    /// off the island while the menu is still tracking.
    @Test func movingOntoARowKeepsTheIslandOpen() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.send(.menuTracking(true))
        p.exit()
        #expect(p.model.isExpanded)
        #expect(p.model.isMenuOpen)
        #expect(p.pending[.collapse] == nil)
        // The menu has the keyboard, so these are not a close.
        p.send(.clickedOutside)
        p.send(.escape)
        #expect(p.model.isExpanded)
        p.replaceArea(pointerInside: false)
        p.send(.menuTracking(false))
        #expect(p.model.isHeldAfterMenu)
        #expect(p.model.isExpanded)
        #expect(p.pending[.collapse] == nil)
        p.wait(30)
        #expect(p.model.isExpanded)
        // Coming back and leaving is a real exit.
        p.enter()
        #expect(!p.model.isHeldAfterMenu)
        p.exit()
        #expect(p.pending[.collapse]?.delay == p.model.behavior.collapseDelay)
        p.fire(.collapse)
        #expect(!p.model.isExpanded)
    }

    @Test func aChoiceThatHidesStaysHiddenAfterTheMenuCloses() {
        var p = HoverRig()
        p.enter()
        p.send(.clicked)
        p.send(.menuTracking(true))
        p.exit()
        p.send(.suppress(.userHidden, true))
        #expect(!p.model.isExpanded)
        p.replaceArea(pointerInside: false)
        p.send(.menuTracking(false))
        #expect(p.model.isSuppressed)
        #expect(!p.model.isExpanded)
        #expect(!p.model.isHeldAfterMenu)
        #expect(p.pending[.collapse] == nil)
    }

    @Test func closingAfterTheMenuStillClosesTheIsland() {
        for close in [IslandEvent.clickedOutside, .escape, .swipe(.up), .command(.collapse)] {
            var p = HoverRig()
            p.enter()
            p.send(.clicked)
            p.send(.menuTracking(true))
            p.exit()
            p.replaceArea(pointerInside: false)
            p.send(.menuTracking(false))
            #expect(p.model.isHeldAfterMenu, "\(close)")
            p.send(close)
            #expect(!p.model.isExpanded, "\(close)")
            #expect(!p.model.isHeldAfterMenu, "\(close)")
        }
    }
}

/// AppKit can report a move that goes nowhere (a drag of zero points, a rebuilt tracking area).
@Suite("Hover intent and moves that go nowhere")
struct HoverIntentStillMoveTests {
    /// A pointer that rested once and has stayed put since, with a move to the same point every 0.1 s.
    private func rested(stillUntil end: TimeInterval) -> HoverIntent {
        var intent = HoverIntent(restDuration: 0.1)
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: 1, y: 0, at: 0.05)
        let fired = intent.check(at: 0.15)
        #expect(fired)
        for tenth in stride(from: 2, through: Int(end * 10), by: 1) {
            let again = intent.move(x: 1, y: 0, at: Double(tenth) / 10)
            #expect(!again)
        }
        return intent
    }

    /// The pause counts from the last real movement, so moving on starts a new rest.
    @Test func theyDoNotHideAPause() {
        var intent = rested(stillUntil: 3)
        _ = intent.move(x: 2, y: 0, at: 3.05)
        #expect(intent.deadline == 3.05 + 0.1)
    }

    /// They still notice that a pointer which stopped has rested.
    @Test func theyCompleteARest() {
        var intent = HoverIntent(restDuration: 0.1)
        intent.enter(x: 0, y: 0, at: 0)
        let moved = intent.move(x: 1, y: 0, at: 0.05)
        let still = intent.move(x: 1, y: 0, at: 0.16)
        #expect(!moved)
        #expect(still)
    }

    /// A position that is not a number is no movement, and the next real one counts.
    @Test func aPositionThatIsNotANumberIsSkipped() {
        var intent = HoverIntent(restDuration: 0.1)
        intent.enter(x: 0, y: 0, at: 0)
        _ = intent.move(x: .nan, y: 0, at: 0.02)
        _ = intent.move(x: 1, y: 0, at: 0.05)
        #expect(intent.deadline == 0.05 + 0.1)
    }
}
