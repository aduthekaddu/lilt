import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func activity(_ id: String, startedAt: Date = t0) -> Activity {
    Activity(id: ActivityID(id), source: "test", priority: .active,
             content: .generic(GenericContent(title: id, symbol: "star")), startedAt: startedAt)
}

/// The host view and the reducer together: pointer samples go through a `HoverIntent`, and a
/// rest becomes `.pointerRested`, the way `IslandHostView` wires them. Time is in seconds from `t0`.
private struct HoverRig {
    var model = IslandModel()
    var intent = HoverIntent(restDuration: IslandBehavior().hoverDelay)
    var pending: [TimerSlot: (timer: TimerToken, delay: TimeInterval)] = [:]
    var time: TimeInterval = 0
    var x = 0.0, y = 0.0

    var now: Date { t0.addingTimeInterval(time) }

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
        intent.enter(x: x, y: y, at: time)
        send(.pointerEntered)
    }

    mutating func exit() {
        intent.exit()
        send(.pointerExited)
    }

    /// Moves at a steady speed (points per second) for a while, sampling at 120 Hz.
    mutating func move(speed: Double, for duration: TimeInterval) {
        let step = 1.0 / 120
        var elapsed = 0.0
        while elapsed < duration - 1e-9 {
            time += step
            elapsed += step
            x += speed * step
            if intent.move(x: x, y: y, at: time) { send(.pointerRested) }
        }
    }

    /// The pointer stays still; the host's check at the deadline is the only thing that runs.
    mutating func wait(_ duration: TimeInterval) {
        let end = time + duration
        if let deadline = intent.deadline, deadline <= end {
            time = deadline
            if intent.check(at: time) { send(.pointerRested) }
        }
        time = end
    }
}

@Suite("Hover intent")
struct HoverIntentTests {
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

    @Test func theIslandGrowsUnderAStillPointerAndStaysClosed() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: true))
        // The peek grew under the pointer: AppKit reports an entry but the pointer never moves.
        p.enter()
        p.wait(5)
        #expect(!p.model.isExpanded)
        p.exit()
        p.fire(.peek)
        // The same for a HUD, and for the plain compact island.
        p.enter()
        p.send(.hud(HUDState(kind: .volume, level: 0.4)))
        p.wait(5)
        #expect(!p.model.isExpanded)
        p.exit()
        p.fire(.hud)
        p.enter()
        p.wait(5)
        #expect(!p.model.isExpanded)
        // Moving, then resting, opens it.
        p.move(speed: 40, for: 0.05)
        p.wait(0.4)
        #expect(p.model.isExpanded)
    }

    @Test func hoveringAPeekHoldsItAndLeavingRestartsItsTimer() {
        var p = HoverRig()
        p.send(.upsert(activity("music"), alert: true))
        #expect(p.pending[.peek] != nil)
        p.enter()
        #expect(p.pending[.peek] == nil)
        p.move(speed: 40, for: 0.1)
        p.wait(10)
        // Held, not opened.
        #expect(p.model.presentation.kind == .peek)
        #expect(!p.model.isExpanded)
        p.time += 0.5
        p.exit()
        #expect(p.pending[.peek]?.delay == p.model.behavior.peekDuration)
        #expect(p.model.presentation.kind == .peek)
        p.fire(.peek)
        #expect(p.model.presentation.kind == .compact)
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

    @Test func theDropZoneIsNotRemembered() {
        var p = twoActivities()
        p.send(.dragEntered)
        p.send(.escape)
        p.send(.clicked)
        #expect(p.model.expansion.page == .activity("b"))
    }
}
