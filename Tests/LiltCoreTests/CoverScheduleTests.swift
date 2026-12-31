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

    // From review: the preset changes while a flip is queued. The task restarts, and the restarted
    // task neither skips nor repeats the wake, and starts the flip with the new spring.
    @Test func aPresetChangeRestartsTheTaskWithoutSkippingOrRepeating() {
        let gentle = MotionSystem(preset: .gentle)
        let lively = MotionSystem(preset: .lively)
        var turn = CoverTurn(resting: .placeholder)
        var schedule = CoverSchedule()
        schedule.appeared(turn, at: now)
        _ = turn.change(to: a, reduceMotion: false, flip: gentle.spring(.flip), fadeDuration: fade, at: now)
        #expect(turn.change(to: b, reduceMotion: false, flip: gentle.spring(.flip), fadeDuration: fade, at: later(0.1)) == .queued)
        schedule.changed(turn, at: later(0.1))
        // The same turn under another preset is another task; the same preset is the same task.
        #expect(CoverTaskKey(turn: turn, motion: gentle) == CoverTaskKey(turn: turn, motion: gentle))
        #expect(CoverTaskKey(turn: turn, motion: gentle) != CoverTaskKey(turn: turn, motion: lively))
        #expect(CoverTaskKey(turn: turn, motion: gentle) != CoverTaskKey(turn: turn, motion: MotionSystem(preset: .gentle, reduceMotion: true)))
        // The old task was asleep; the restarted one sleeps until the same moment.
        let before = schedule.step(turn, cancelled: false, at: later(0.12))
        #expect(schedule.step(turn, cancelled: true, at: later(0.15)) == .stop)
        #expect(schedule.step(turn, cancelled: false, at: later(0.15)) == before)
        #expect(before == .sleep(until: later(fade)))
        // It wakes once, and the flip takes the settings current now.
        #expect(schedule.step(turn, cancelled: false, at: later(fade)) == .startPending)
        #expect(turn.wake(at: later(fade), reduceMotion: lively.reduceMotion, flip: lively.spring(.flip), fadeDuration: fade) == .flip)
        #expect(turn.flipSpring == lively.spring(.flip))
        schedule.changed(turn, at: later(fade))
        // A further restart for the started turn waits for it to settle; nothing starts again.
        #expect(schedule.step(turn, cancelled: false, at: later(fade + 0.01)) == .sleep(until: turn.settleDate))
        #expect(turn.wake(at: later(fade + 0.01), reduceMotion: false, flip: gentle.spring(.flip), fadeDuration: fade) == nil)
        #expect(turn.flipSpring == lively.spring(.flip))
        // Releasing after settling is the same however often the task restarts.
        #expect(schedule.step(turn, cancelled: false, at: turn.settleDate) == .released)
        let pinned = schedule.pinned
        #expect(schedule.step(turn, cancelled: false, at: turn.settleDate) == .released)
        #expect(schedule.pinned == pinned && pinned == [b])
    }
}
