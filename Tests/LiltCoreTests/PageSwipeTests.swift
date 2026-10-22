import Foundation
import Testing
@testable import LiltCore

/// Drives `PageSwipe` on a clock the test owns.
private struct SwipeRig {
    var swipe = PageSwipe()
    var time = 0.0
    var width = 300.0
    var canPrevious = true
    var canNext = true
    var reduceMotion = false
    var spring = MotionSystem().spring(.content)
    var commits: [Bool] = []

    var context: PageSwipe.Context {
        PageSwipe.Context(width: width, canPrevious: canPrevious, canNext: canNext,
                          reduceMotion: reduceMotion, spring: spring)
    }

    mutating func began() {
        take(swipe.feed(.init(dx: 0, dy: 0, time: time, phase: .began), context))
    }

    @discardableResult
    mutating func move(_ dx: Double, _ dy: Double = 0, dt: Double = 0.016) -> PageSwipe.Outcome {
        time += dt
        let outcome = swipe.feed(.init(dx: dx, dy: dy, time: time, phase: .changed), context)
        take(outcome)
        return outcome
    }

    @discardableResult
    mutating func end(dt: Double = 0.016) -> PageSwipe.Outcome {
        time += dt
        let outcome = swipe.feed(.init(dx: 0, dy: 0, time: time, phase: .ended), context)
        take(outcome)
        return outcome
    }

    private mutating func take(_ outcome: PageSwipe.Outcome) {
        if case .commit(let next) = outcome { commits.append(next) }
    }
}

@Suite("Page swipe")
struct PageSwipeTests {
    @Test func aSidewaysDragPastAThirdCommitsOnePage() {
        var rig = SwipeRig()
        rig.began()
        // Slow enough that the release is not a flick: one long sample, then a pause.
        rig.move(-120, dt: 0.4)
        #expect(rig.swipe.snapshot.axis == .horizontal)
        #expect(abs(rig.swipe.snapshot.offset + 120) < 0.001)
        let outcome = rig.end(dt: 0.2)
        #expect(outcome == .commit(next: true))
        #expect(rig.commits == [true])
        #expect(rig.swipe.snapshot.committed)
        #expect(rig.swipe.isSettling)
        // However far the spring still has to go, it is headed to exactly one page.
        _ = rig.swipe.advance(to: rig.time + 5)
        #expect(abs(rig.swipe.snapshot.offset + rig.width) < 0.5)
    }

    @Test func aShortSlowDragSpringsBack() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-50, dt: 0.4)
        #expect(rig.end(dt: 0.2) == .none)
        #expect(rig.commits.isEmpty)
        #expect(!rig.swipe.snapshot.committed)
        #expect(rig.swipe.isSettling)
        _ = rig.swipe.advance(to: rig.time + 5)
        #expect(abs(rig.swipe.snapshot.offset) < 0.5)
        #expect(!rig.swipe.snapshot.committed)
    }

    @Test func aFlickCommitsBeforeTheDistanceThreshold() {
        var rig = SwipeRig()
        rig.began()
        // 40 pt in 0.02 s is 2,000 pt/s, past 500, and just past the 30 pt minimum.
        rig.move(-40, dt: 0.02)
        #expect(rig.swipe.snapshot.offset == -40)
        #expect(rig.end(dt: 0.01) == .commit(next: true))
        #expect(rig.commits == [true])
    }

    @Test func aTinyFlickDoesNotCommit() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-20, dt: 0.01)
        #expect(rig.end(dt: 0.01) == .none)
        #expect(rig.commits.isEmpty)
    }

    @Test func theEndsResistAndSpringBack() {
        let width = 300.0
        let drag = 300.0
        let expected = (1 - 1 / (drag * PageSwipe.rubberCoefficient / width + 1)) * width
        #expect(expected < drag)
        #expect(expected > 0)

        var first = SwipeRig()
        first.canPrevious = false
        first.began()
        first.move(drag, dt: 0.3)
        #expect(abs(first.swipe.snapshot.offset - expected) < 0.001)
        #expect(first.end(dt: 0.2) == .none)
        #expect(first.commits.isEmpty)

        var last = SwipeRig()
        last.canNext = false
        last.began()
        last.move(-drag, dt: 0.3)
        #expect(abs(last.swipe.snapshot.offset + expected) < 0.001)
        #expect(last.end(dt: 0.2) == .none)
        #expect(last.commits.isEmpty)
    }

    @Test func travelPastOnePageStillCommitsOnlyThatPage() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-2_000, dt: 0.5)
        let offset = rig.swipe.snapshot.offset
        #expect(offset < -rig.width)
        #expect(offset > -2_000)
        #expect(rig.end(dt: 0.2) == .commit(next: true))
        #expect(rig.commits == [true])
        _ = rig.swipe.advance(to: rig.time + 5)
        #expect(abs(rig.swipe.snapshot.offset + rig.width) < 0.5)
    }

    @Test func aDiagonalStartDoesNotPage() {
        var rig = SwipeRig()
        rig.began()
        let outcome = rig.move(80, 80, dt: 0.1)
        #expect(outcome == .none)
        #expect(rig.swipe.snapshot.axis == .vertical)
        #expect(rig.swipe.snapshot.offset == 0)
        #expect(rig.end(dt: 0.2) == .none)
        #expect(rig.commits.isEmpty)
    }

    @Test func aVerticalStartOpensOrDismissesAndDoesNotPage() {
        var down = SwipeRig()
        down.began()
        #expect(down.move(2, 40) == .vertical(.down))
        #expect(down.swipe.snapshot.axis == .vertical)
        #expect(down.swipe.snapshot.offset == 0)
        #expect(down.move(0, 30) == .none)
        #expect(down.end() == .none)
        #expect(down.commits.isEmpty)

        var up = SwipeRig()
        up.began()
        #expect(up.move(-1, -40) == .vertical(.up))
        #expect(up.commits.isEmpty)
    }

    @Test func aSidewaysStartStaysSideways() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-20)
        #expect(rig.swipe.snapshot.axis == .horizontal)
        let outcome = rig.move(0, 80)
        #expect(outcome == .none)
        #expect(rig.swipe.snapshot.axis == .horizontal)
        #expect(rig.swipe.snapshot.offset == -20)
    }

    @Test func momentumAfterTheLiftDoesNothing() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-120, dt: 0.4)
        _ = rig.end(dt: 0.2)
        let settled = rig.swipe
        var nudged = rig
        let momentum = PageSwipe.Sample(dx: -400, dy: 0, time: rig.time + 0.02, phase: nil, momentum: true)
        #expect(nudged.swipe.feed(momentum, nudged.context) == .none)
        #expect(nudged.swipe.snapshot == settled.snapshot)
        let later = rig.time + 0.1
        _ = rig.swipe.advance(to: later)
        _ = nudged.swipe.advance(to: later)
        #expect(nudged.swipe.snapshot.offset == rig.swipe.snapshot.offset)
        #expect(nudged.commits == rig.commits)
    }

    @Test func aWheelNeverStartsOrMovesAPage() {
        var rig = SwipeRig()
        let wheel = PageSwipe.Sample(dx: -200, dy: 0, time: 1, phase: nil, momentum: false)
        #expect(rig.swipe.feed(wheel, rig.context) == .none)
        #expect(rig.swipe.snapshot == PageSwipe.Snapshot())
        rig.began()
        rig.move(-30)
        let followed = rig.swipe.snapshot.offset
        #expect(rig.swipe.feed(.init(dx: -80, dy: 0, time: rig.time, phase: nil), rig.context) == .none)
        #expect(rig.swipe.snapshot.offset == followed)
    }

    @Test func reversingDirectionFollowsTheFingerAndCommitsOnce() {
        var back = SwipeRig()
        back.began()
        back.move(-200, dt: 0.05)
        #expect(back.swipe.snapshot.offset == -200)
        back.move(160, dt: 0.05)
        #expect(abs(back.swipe.snapshot.offset + 40) < 0.001)
        #expect(back.end(dt: 0.2) == .none)
        #expect(back.commits.isEmpty)

        var across = SwipeRig()
        across.began()
        across.move(-200, dt: 0.05)
        across.move(350, dt: 0.05)
        #expect(abs(across.swipe.snapshot.offset - 150) < 0.001)
        #expect(across.end(dt: 0.2) == .commit(next: false))
        #expect(across.commits == [false])
    }

    @Test func aSecondGestureTakesOverTheSettlingPage() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-80, dt: 0.4)
        _ = rig.end(dt: 0.2)
        #expect(rig.swipe.isSettling)
        let release = rig.time
        let later = release + 0.05
        let expected = rig.spring.released(offset: -80, velocity: 0, after: 0.05).offset
        #expect(expected > -80)
        #expect(expected < 0)
        rig.time = later
        rig.began()
        #expect(abs(rig.swipe.snapshot.offset - expected) < 0.001)
        rig.move(-30, dt: 0.02)
        #expect(abs(rig.swipe.snapshot.offset - (expected - 30)) < 0.001)
        #expect(rig.swipe.snapshot.axis == .horizontal)
        #expect(rig.swipe.snapshot.active)
    }

    @Test func aGestureAfterArrivalContinuesFromThePageItLandedOn() {
        var rig = SwipeRig()
        rig.began()
        rig.move(-120, dt: 0.4)
        _ = rig.end(dt: 0.2)
        #expect(rig.swipe.advance(to: rig.time + 5) == .arrived)
        #expect(abs(rig.swipe.snapshot.offset + rig.width) < 0.5)
        #expect(!rig.swipe.isSettling)
        rig.time += 5
        rig.began()
        #expect(abs(rig.swipe.snapshot.offset + rig.width) < 0.5)
        rig.move(20, dt: 0.02)
        #expect(abs(rig.swipe.snapshot.offset + rig.width - 20) < 0.5)
    }

    @Test func reduceMotionCommitsOnceWithoutMoving() {
        var rig = SwipeRig()
        rig.reduceMotion = true
        rig.began()
        rig.move(-2_000, dt: 0.2)
        #expect(rig.swipe.snapshot.offset == 0)
        #expect(!rig.swipe.snapshot.committed)
        #expect(rig.swipe.snapshot.axis == .horizontal)
        rig.move(-400, dt: 0.05)
        #expect(rig.commits.isEmpty)
        #expect(rig.end(dt: 0.05) == .commit(next: true))
        #expect(rig.commits == [true])
        #expect(rig.swipe.snapshot.offset == 0)
        #expect(!rig.swipe.isSettling)
        #expect(rig.swipe.snapshot.committed)
    }
}
