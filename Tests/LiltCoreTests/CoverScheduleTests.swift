import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func later(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }

@Suite("Cover schedule")
struct CoverScheduleTests {
    private let a = ArtworkHold.Face.artwork("a")
    private let b = ArtworkHold.Face.artwork("b")
    private let c = ArtworkHold.Face.artwork("c")
    private let fade = MotionSystem.artworkCrossFade

    private func change(_ turn: inout CoverTurn, to face: ArtworkHold.Face, reduceMotion: Bool = true, at time: Date) -> CoverTurn.Outcome {
        turn.change(to: face, reduceMotion: reduceMotion, flip: MotionSystem().spring(.flip), fadeDuration: fade, at: time)
    }

    /// A fade to `b` with `c` queued behind it, on screen.
    private func queued() -> (CoverTurn, CoverSchedule) {
        var turn = CoverTurn(resting: a)
        var schedule = CoverSchedule()
        schedule.appeared(turn, at: now)
        _ = change(&turn, to: b, at: now)
        schedule.changed(turn, at: now)
        #expect(change(&turn, to: c, at: later(0.05)) == .queued)
        schedule.changed(turn, at: later(0.05))
        return (turn, schedule)
    }

    @Test func aWakeThatArrivesEarlySleepsAgain() {
        var (turn, schedule) = queued()
        #expect(schedule.step(turn, cancelled: false, at: later(0.05)) == .sleep(until: later(fade)))
        // The sleep ended a moment early: sleep again, start nothing.
        #expect(schedule.step(turn, cancelled: false, at: later(fade - 0.002)) == .sleep(until: later(fade)))
        #expect(turn.pending?.face == c)
        #expect(schedule.step(turn, cancelled: false, at: later(fade)) == .startPending)
        #expect(turn.wake(at: later(fade), reduceMotion: true, flip: MotionSystem().spring(.flip), fadeDuration: fade) == .fade)
        schedule.changed(turn, at: later(fade))
        #expect(schedule.pinned.isSuperset(of: [b, c]))
    }

    @Test func disappearingWhileAWakeIsPendingReleasesPinsAndStartsNothing() {
        var (turn, schedule) = queued()
        #expect(schedule.pinned.isSuperset(of: [a, b, c]))
        schedule.disappeared()
        #expect(schedule.pinned.isEmpty)
        // Even if the sleeping task wakes before it learns of its cancellation, it stops.
        #expect(schedule.step(turn, cancelled: false, at: later(fade)) == .stop)
        #expect(schedule.step(turn, cancelled: true, at: later(fade)) == .stop)
        // A change arriving afterwards pins nothing.
        _ = change(&turn, to: a, at: later(1))
        schedule.changed(turn, at: later(1))
        #expect(schedule.pinned.isEmpty)
    }

    @Test func aCancelledTaskStops() {
        var (turn, schedule) = queued()
        #expect(schedule.step(turn, cancelled: true, at: later(fade)) == .stop)
        #expect(turn.pending?.face == c)
        #expect(turn.wake(at: later(fade - 0.01), reduceMotion: true, flip: MotionSystem().spring(.flip), fadeDuration: fade) == nil)
    }

    @Test func settlingReleasesTheFacesNoLongerShown() {
        var turn = CoverTurn(resting: a)
        var schedule = CoverSchedule()
        schedule.appeared(turn, at: now)
        #expect(schedule.pinned == [a])
        #expect(change(&turn, to: b, reduceMotion: false, at: now) == .flip)
        schedule.changed(turn, at: now)
        #expect(schedule.pinned == [a, b])
        guard case .sleep(let until) = schedule.step(turn, cancelled: false, at: later(0.1)) else {
            Issue.record("expected to sleep until the flip settles")
            return
        }
        #expect(until == turn.settleDate)
        #expect(schedule.step(turn, cancelled: false, at: until) == .released)
        #expect(schedule.pinned == [b])
    }

    @Test func reappearingPinsWhatIsShownAgain() {
        var turn = CoverTurn(resting: a)
        var schedule = CoverSchedule()
        schedule.appeared(turn, at: now)
        schedule.disappeared()
        _ = change(&turn, to: b, at: later(1))
        schedule.appeared(turn, at: later(1))
        #expect(schedule.isOnScreen && schedule.pinned == [a, b])
    }
}
