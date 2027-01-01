import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Suite("Artwork hold")
struct ArtworkHoldTests {
    private func showing(_ id: String) -> ArtworkHold {
        var hold = ArtworkHold()
        hold.want(id, available: true, now: now)
        return hold
    }

    @Test func availableArtworkShowsAtOnce() {
        #expect(showing("a").face == .artwork("a"))
        #expect(showing("a").deadline == nil)
    }

    @Test func aNewTrackKeepsThePreviousCoverUntilItsOwnArrives() {
        var hold = showing("a")
        hold.want("b", available: false, now: now)
        #expect(hold.face == .artwork("a"))
        #expect(hold.deadline == now.addingTimeInterval(MotionSystem.artworkWait))
        hold.arrived("b")
        #expect(hold.face == .artwork("b"))
        #expect(hold.deadline == nil)
    }

    @Test func aTrackWithoutArtworkHoldsTheCoverToo() {
        var hold = showing("a")
        hold.want(nil, available: false, now: now)
        #expect(hold.face == .artwork("a"))
        hold.expire(now: now.addingTimeInterval(MotionSystem.artworkWait))
        #expect(hold.face == .placeholder)
    }

    @Test func theHoldEndsAfterTheWaitEvenWhenUpdatesKeepComing() {
        var hold = showing("a")
        hold.want("b", available: false, now: now)
        // Position updates for the same track must not extend the hold.
        hold.want("b", available: false, now: now.addingTimeInterval(0.6))
        hold.expire(now: now.addingTimeInterval(0.9))
        #expect(hold.face == .artwork("a"))
        hold.expire(now: now.addingTimeInterval(MotionSystem.artworkWait))
        #expect(hold.face == .placeholder)
        // A cover arriving late still replaces the placeholder.
        hold.arrived("b")
        #expect(hold.face == .artwork("b"))
    }

    @Test func artworkForAnEarlierTrackIsIgnored() {
        var hold = showing("a")
        hold.want("c", available: false, now: now)
        hold.arrived("b")
        #expect(hold.face == .artwork("a"))
    }

    @Test func aNewPlayerDoesNotInheritTheLastCover() {
        var hold = showing("a")
        hold.want("b", available: false, now: now, holdPrevious: false)
        #expect(hold.face == .placeholder)
        #expect(hold.deadline == nil)
    }

    @Test func theSameTrackNeverHolds() {
        var hold = showing("a")
        hold.want("a", available: false, now: now)
        #expect(hold.face == .artwork("a"))
        #expect(hold.deadline == nil)
    }
}

/// Shares of the screen differ by at most `tolerance` for every face.
private func close(_ lhs: [ArtworkHold.Face: Double], _ rhs: [ArtworkHold.Face: Double], _ tolerance: Double = 0.001) -> Bool {
    Set(lhs.keys).union(rhs.keys).allSatisfy { abs(lhs[$0, default: 0] - rhs[$0, default: 0]) <= tolerance }
}

@Suite("Cover turns")
struct CoverTurnTests {
    private let a = ArtworkHold.Face.artwork("a")
    private let b = ArtworkHold.Face.artwork("b")
    private let c = ArtworkHold.Face.artwork("c")
    private let d = ArtworkHold.Face.artwork("d")
    private let e = ArtworkHold.Face.artwork("e")
    private let flip = MotionSystem().spring(.flip)
    private let fadeTime = MotionSystem.artworkCrossFade

    private func later(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }

    @discardableResult
    private func change(_ turn: inout CoverTurn, to face: ArtworkHold.Face, fading reduceMotion: Bool, at time: Date) -> CoverTurn.Outcome {
        turn.change(to: face, reduceMotion: reduceMotion, flip: flip, fadeDuration: fadeTime, at: time)
    }

    @Test func aFlipShowsTheOldFaceThenTheNewOne() {
        var turn = CoverTurn(resting: a)
        #expect(change(&turn, to: b, fading: false, at: now) == .flip)
        #expect(turn.angle == 180)
        #expect(turn.faces(at: 0).from == a)
        #expect(turn.faces(at: 0).to == b)
        #expect(turn.weights(at: now) == [a: 1])
        #expect(turn.weights(at: later(3)) == [b: 1])
        #expect(CoverTurn.visibleHalfTurn(at: 80) == 0)
        #expect(CoverTurn.visibleHalfTurn(at: 100) == 1)
    }

    /// The card the view draws. Outgoing until the edge, incoming from the edge onward, and the
    /// face that was already showing at the instant the change is applied.
    @Test func eachPhaseOfATurnShowsOneFace() {
        var turn = CoverTurn(resting: a)
        #expect(change(&turn, to: b, fading: false, at: now) == .flip)
        #expect(turn.card(at: turn.flipState(at: now).angle).face == a)
        #expect(turn.card(at: 0) == CoverTurn.CardFace(face: a, degrees: 0))
        #expect(turn.card(at: 45) == CoverTurn.CardFace(face: a, degrees: 45))
        let nearEdge = turn.card(at: 89)
        #expect(nearEdge.face == a)
        #expect(abs(nearEdge.degrees - 89) < 1e-9)
        #expect(turn.card(at: 90) == CoverTurn.CardFace(face: b, degrees: -90))
        #expect(turn.card(at: 135) == CoverTurn.CardFace(face: b, degrees: -45))
        #expect(turn.card(at: 180) == CoverTurn.CardFace(face: b, degrees: 0))
    }

    /// What `CoverArt` draws when the live face has already changed and the turn has not.
    @Test func aStoredTurnKeepsTheOldFaceUntilTheChangeIsApplied() {
        let stored = CoverTurn(resting: a)
        #expect(CoverTurn.resolved(stored, liveFace: b).card(at: 0).face == a)
        #expect(CoverTurn.resolved(nil, liveFace: b).card(at: 0).face == b)
    }

    /// Reduce Motion, and a change to the placeholder, fade. The new face starts transparent.
    @Test func aFadeStartsWithTheOutgoingCoverFullyShown() {
        var fading = CoverTurn(resting: a)
        #expect(change(&fading, to: b, fading: true, at: now) == .fade)
        #expect(fading.fadeFraction(at: fading.fadeValue(at: now)) == 0)
        #expect(fading.weights(at: now) == [a: 1])
        #expect(fading.card(at: fading.flipState(at: now).angle).face == a)

        var placeholder = CoverTurn(resting: a)
        #expect(change(&placeholder, to: .placeholder, fading: false, at: now) == .fade)
        #expect(placeholder.fadeFraction(at: placeholder.fadeValue(at: now)) == 0)
        #expect(placeholder.weights(at: now) == [a: 1])
    }

    @Test func consecutiveFlipsAlternateFaces() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: false, at: now)
        change(&turn, to: c, fading: false, at: later(2))
        #expect(turn.angle == 360)
        #expect(turn.faces(at: 180).from == b)
        #expect(turn.faces(at: 180).to == c)
        #expect(turn.weights(at: later(5)) == [c: 1])
    }

    @Test func anEarlyInterruptedFlipKeepsTheVisibleFace() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: false, at: now)
        let before = turn.flipState(at: later(0.05))
        #expect(before.angle > 0 && before.angle < 90)
        change(&turn, to: c, fading: false, at: later(0.05))
        // `a` is still showing and stays; `c` takes the place `b` was turning into.
        #expect(turn.angle == 180)
        #expect(turn.weights(at: later(0.05)) == [a: 1])
        #expect(turn.faces(at: before.angle).to == c)
        // The spring retargets from where it is, at the speed it had.
        let after = turn.flipState(at: later(0.05))
        #expect(abs(after.angle - before.angle) < 1e-9 && abs(after.velocity - before.velocity) < 1e-9)
        #expect(turn.weights(at: later(3)) == [c: 1])
    }

    @Test func aFlipInterruptedLateKeepsTheVisibleFace() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: false, at: now)
        let before = turn.flipState(at: later(0.3)).angle
        #expect(before > 90 && before < 180)
        change(&turn, to: c, fading: false, at: later(0.3))
        // `b` has turned in and stays on screen; `c` follows it.
        #expect(turn.angle == 360)
        #expect(turn.weights(at: later(0.3)) == [b: 1])
        #expect(turn.weights(at: later(5)) == [c: 1])
    }

    /// Against a damped spring integrated step by step, below, at and past critical damping.
    @Test func aSpringFollowsItsEquationOfMotion() {
        for spring in [flip, MotionSystem.base(.open), SpringSpec(response: 0.4, dampingRatio: 1.3)] {
            let w = spring.angularFrequency
            func pull(_ x: Double, _ v: Double) -> Double { -w * w * (x - 1) - 2 * spring.dampingRatio * w * v }
            var x = 0.0, v = 0.0
            let dt = 0.0005
            for step in 1...3_000 {
                let v2 = v + dt / 2 * pull(x, v), a2 = pull(x + dt / 2 * v, v2)
                x += dt * v2
                v += dt * a2
                let t = Double(step) * dt
                #expect(abs(spring.value(at: t) - x) < 1e-3, "\(spring) at \(t)")
                #expect(abs(spring.released(offset: -1, velocity: 0, after: t).velocity - v) < 1e-2, "\(spring) at \(t)")
            }
        }
    }

    @Test func theEaseInOutCurveMatchesSwiftUIs() {
        let curve = TimingCurve.easeInOut
        #expect(curve.value(at: 0) == 0)
        #expect(abs(curve.value(at: 1) - 1) < 1e-9)
        #expect(abs(curve.value(at: 0.5) - 0.5) < 1e-6)
        #expect(abs(curve.value(at: 0.2) + curve.value(at: 0.8) - 1) < 1e-6)
        #expect(curve.value(at: 0.2) < 0.2)
    }

    /// The most any face's weight can change in one 60 Hz frame of a single fade.
    private var largestFrameStep: Double {
        let frame = (1.0 / 60) / fadeTime
        return stride(from: 0.0, through: 1, by: 0.0005).map {
            TimingCurve.easeInOut.value(at: $0 + frame) - TimingCurve.easeInOut.value(at: $0)
        }.max()!
    }

    /// One 60 Hz frame of a played sequence.
    private struct Frame {
        let time: Double
        let weights: [ArtworkHold.Face: Double]
    }

    /// A played sequence: its frames, what each change did (by face), and the final state.
    private struct Run {
        var frames: [Frame] = []
        var outcomes: [(face: ArtworkHold.Face, outcome: CoverTurn.Outcome)] = []
        var mostLayers = 0
        var turn: CoverTurn

        /// The largest change in any face's weight between consecutive frames in `range`.
        func largestStep(in range: ClosedRange<Double> = 0...10) -> Double {
            let frames = self.frames.filter { range.contains($0.time) }
            return zip(frames, frames.dropFirst()).map { last, next in
                Set(last.weights.keys).union(next.weights.keys)
                    .map { abs(next.weights[$0, default: 0] - last.weights[$0, default: 0]) }.max() ?? 0
            }.max() ?? 0
        }

        func outcome(of face: ArtworkHold.Face) -> CoverTurn.Outcome? { outcomes.last { $0.face == face }?.outcome }
    }

    /// Plays `deliveries` (seconds after start, cover) as `CoverArt` does: each change at its time,
    /// and whatever `nextWake` schedules at that moment through `wake(at:)`. Samples every 60 Hz
    /// frame, and checks that no change or wake alters what is on screen at the moment it happens.
    private func play(_ deliveries: [(Double, ArtworkHold.Face)], from start: ArtworkHold.Face, reduceMotion: Bool) -> Run {
        var run = Run(turn: CoverTurn(resting: start))
        var queue = deliveries
        let step = 0.0005
        let frame = 1.0 / 60
        var nextFrame = 0.0
        for i in 0...Int(2 / step) {
            let t = Double(i) * step
            let time = later(t)
            while let first = queue.first, first.0 <= t + 1e-12 {
                queue.removeFirst()
                let before = run.turn.weights(at: time)
                let outcome = change(&run.turn, to: first.1, fading: reduceMotion, at: time)
                if outcome != .queued { run.outcomes.append((first.1, outcome)) }
                #expect(close(run.turn.weights(at: time), before, 1e-9), "change at \(first.0)")
            }
            let wake = run.turn.nextWake
            if wake.action == .startPending, time >= wake.date {
                let before = run.turn.weights(at: time)
                let face = run.turn.pending!.face
                let outcome = run.turn.wake(at: time, reduceMotion: reduceMotion, flip: flip, fadeDuration: fadeTime)
                #expect(outcome != nil && outcome != .queued)
                if let outcome { run.outcomes.append((face, outcome)) }
                #expect(close(run.turn.weights(at: time), before, 1e-9), "queued change started at \(t)")
            }
            run.mostLayers = max(run.mostLayers, run.turn.under.count)
            if t + 1e-12 >= nextFrame {
                run.frames.append(Frame(time: t, weights: run.turn.weights(at: time)))
                nextFrame += frame
            }
        }
        return run
    }

    // The case from the second review: with Reduce Motion, four covers inside one fade's length.
    @Test func reviewedFadeSequenceStaysContinuous() {
        let run = play([(0, b), (0.125, c), (0.1875, d), (0.25, e)], from: a, reduceMotion: true)
        #expect(run.largestStep() > 0.02 && run.largestStep() <= largestFrameStep + 1e-9)
        // The bound is far below the 23 % a dropped layer used to jump by.
        #expect(largestFrameStep < 0.15)
        #expect(run.frames.last?.weights == [e: 1])
        // `c` was replaced while it waited, so it never reached the screen.
        #expect(run.frames.allSatisfy { $0.weights[c] == nil })
        // Never more than the composite a fade started from and the face fading in.
        #expect(run.mostLayers <= 1)
    }

    @Test func fasterFadeSequenceStaysContinuous() {
        let faces = [b, c, d, e, a, b, c, d]
        let run = play(faces.enumerated().map { (Double($0.offset) * 0.03, $0.element) }, from: a, reduceMotion: true)
        #expect(run.largestStep() > 0.02 && run.largestStep() <= largestFrameStep + 1e-9)
        #expect(run.frames.last?.weights == [d: 1])
        #expect(run.turn.pending == nil)
        #expect(run.mostLayers <= 1)
    }

    // The case from the third review, with motion: the hold expires and the placeholder starts to
    // fade in at 0 ms, decoded B arrives at 50 ms and decoded C at 100 ms.
    @Test func aStalePlaceholderGivesWayToRealCovers() {
        let run = play([(0, .placeholder), (0.05, b), (0.1, c)], from: a, reduceMotion: false)
        let atC = run.frames.last { $0.time <= 0.1 }!.weights[.placeholder, default: 0]
        let atB = run.frames.last { $0.time <= 0.05 }!.weights[.placeholder, default: 0]
        #expect(atB > 0 && atB < 0.25)
        // The placeholder stops growing the moment a real cover arrives and only fades from then on.
        #expect(run.frames.filter { $0.time >= 0.05 }.allSatisfy { $0.weights[.placeholder, default: 0] <= atB + 1e-9 })
        #expect(run.frames.filter { $0.time >= 0.1 }.allSatisfy { $0.weights[.placeholder, default: 0] <= atC + 1e-9 })
        // B did not wait for the placeholder: it fades in at once over it and A, which fade out together.
        #expect(run.outcomes.map(\.face) == [.placeholder, b, c])
        #expect(run.outcome(of: b) == .fade)
        #expect(run.largestStep(in: 0...0.3) <= largestFrameStep + 1e-9)
        #expect(run.mostLayers <= 2)
        // C waited behind B's fade and starts from B alone, a real cover, so it turns over.
        #expect(run.outcome(of: c) == .flip)
        #expect(run.frames.filter { $0.time > 0.3 }.allSatisfy { $0.weights[.placeholder] == nil })
        #expect(run.frames.last?.weights == [c: 1])
    }

    // The same ordering with Reduce Motion: every change fades, and C is reached by a fade.
    @Test func aStalePlaceholderGivesWayWithReduceMotion() {
        let run = play([(0, .placeholder), (0.05, b), (0.1, c)], from: a, reduceMotion: true)
        let atC = run.frames.last { $0.time <= 0.1 }!.weights[.placeholder, default: 0]
        #expect(run.frames.filter { $0.time >= 0.1 }.allSatisfy { $0.weights[.placeholder, default: 0] <= atC + 1e-9 })
        #expect(run.outcome(of: b) == .fade && run.outcome(of: c) == .fade)
        #expect(run.largestStep() <= largestFrameStep + 1e-9)
        #expect(run.frames.last?.weights == [c: 1])
    }

    // A cover arriving while the placeholder is still appearing fades in from that blend, never flips out of it.
    @Test func aCoverDuringAPlaceholderFadeFadesIn() {
        let run = play([(0, .placeholder), (0.1, c)], from: a, reduceMotion: false)
        let atC = run.frames.last { $0.time <= 0.1 }!.weights[.placeholder, default: 0]
        #expect(atC > 0)
        #expect(run.frames.filter { $0.time >= 0.1 }.allSatisfy { $0.weights[.placeholder, default: 0] <= atC + 1e-9 })
        #expect(run.outcome(of: c) == .fade)
        #expect(run.turn.angle == 0)
        #expect(run.largestStep() <= largestFrameStep + 1e-9)
        #expect(run.frames.last?.weights == [c: 1])
    }

    // The provider's previous face was the placeholder, but C starts from A alone: it turns over.
    @Test func aQueuedChangeDecidesItsTransitionWhenItStarts() {
        var turn = CoverTurn(resting: .placeholder)
        #expect(change(&turn, to: a, fading: false, at: now) == .fade)
        #expect(change(&turn, to: .placeholder, fading: false, at: later(0.1)) == .queued)
        #expect(change(&turn, to: c, fading: false, at: later(0.15)) == .queued)
        #expect(turn.nextWake.action == .startPending)
        #expect(turn.nextWake.date == later(fadeTime))
        #expect(turn.wake(at: later(fadeTime), reduceMotion: false, flip: flip, fadeDuration: fadeTime) == .flip)
        #expect(turn.weights(at: later(fadeTime)) == [a: 1])
        #expect(turn.weights(at: later(3)) == [c: 1])
        // Queued behind a fade that started from the placeholder, a cover still turns over from
        // the real cover that fade ends on.
        var other = CoverTurn(resting: a)
        change(&other, to: .placeholder, fading: false, at: now)
        change(&other, to: b, fading: false, at: later(0.05))
        #expect(change(&other, to: c, fading: false, at: later(0.1)) == .queued)
        #expect(other.wake(at: later(0.05 + fadeTime), reduceMotion: false, flip: flip, fadeDuration: fadeTime) == .flip)
    }

    // From review: a flip queued under one preset starts after the preset changed. The turn takes
    // the spring current when it starts, and predicts the card with exactly that spring.
    @Test func aQueuedFlipUsesTheSpringCurrentWhenItStarts() {
        let gentle = MotionSystem(preset: .gentle).spring(.flip)
        let lively = MotionSystem(preset: .lively).spring(.flip)
        #expect(gentle != lively)
        var turn = CoverTurn(resting: .placeholder)
        turn.change(to: a, reduceMotion: false, flip: gentle, fadeDuration: fadeTime, at: now)
        #expect(turn.change(to: b, reduceMotion: false, flip: gentle, fadeDuration: fadeTime, at: later(0.1)) == .queued)
        // The preset changed while the flip waited.
        #expect(turn.wake(at: later(fadeTime), reduceMotion: false, flip: lively, fadeDuration: fadeTime) == .flip)
        #expect(turn.flipSpring == lively)
        // The model's angle follows the stored spring's step response from rest.
        for t in stride(from: 0.0, through: 0.6, by: 0.05) {
            let expected = 180 * lively.value(at: t)
            #expect(abs(turn.flipState(at: later(fadeTime + t)).angle - expected) < 1e-3, "t \(t): \(turn.flipState(at: later(fadeTime + t)).angle) vs \(expected)")
        }
        // A later preset change does not touch a turn already running.
        let settle = turn.settleDate
        #expect(turn.flipSpring == lively && turn.settleDate == settle)
    }

    @Test func theViewWakesOnlyWhenSomethingIsDue() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: true, at: now)
        #expect(turn.nextWake.action == .settled && turn.nextWake.date == later(fadeTime))
        change(&turn, to: c, fading: true, at: later(0.1))
        #expect(turn.nextWake.action == .startPending && turn.nextWake.date == later(fadeTime))
        // Woken a moment early, nothing starts and the change still waits.
        #expect(turn.wake(at: later(fadeTime - 0.001), reduceMotion: true, flip: flip, fadeDuration: fadeTime) == nil)
        #expect(turn.pending?.face == c)
        #expect(turn.wake(at: later(fadeTime), reduceMotion: true, flip: flip, fadeDuration: fadeTime) == .fade)
        #expect(turn.nextWake.action == .settled && turn.nextWake.date == later(2 * fadeTime))
        #expect(turn.wake(at: later(1), reduceMotion: true, flip: flip, fadeDuration: fadeTime) == nil)
    }

    @Test func aFadeInterruptedEarlyQueuesTheNextCover() {
        var turn = CoverTurn(resting: a)
        #expect(change(&turn, to: b, fading: true, at: now) == .fade)
        let moment = later(0.1)
        let before = turn.weights(at: moment)
        #expect(before[a, default: 0] > 0.5)
        #expect(change(&turn, to: c, fading: true, at: moment) == .queued)
        // The running fade carries on untouched: `a` stays dominant and `c` waits.
        #expect(close(turn.weights(at: moment), before))
        #expect(turn.weights(at: later(0.2))[c] == nil)
        #expect(turn.wake(at: later(0.2), reduceMotion: true, flip: flip, fadeDuration: fadeTime) == nil)
        #expect(turn.weights(at: later(fadeTime)) == [b: 1])
        #expect(turn.wake(at: later(fadeTime), reduceMotion: true, flip: flip, fadeDuration: fadeTime) == .fade)
        #expect(turn.weights(at: later(fadeTime)) == [b: 1])
        #expect(turn.weights(at: later(2 * fadeTime)) == [c: 1])
    }

    @Test func aFadeInterruptedLateQueuesTheNextCover() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: true, at: now)
        let moment = later(0.2)
        let before = turn.weights(at: moment)
        #expect(before[b, default: 0] > 0.5)
        #expect(change(&turn, to: c, fading: true, at: moment) == .queued)
        #expect(close(turn.weights(at: moment), before))
        #expect(turn.wake(at: later(fadeTime), reduceMotion: true, flip: flip, fadeDuration: fadeTime) == .fade)
        // The queued fade starts from `b` alone; `a` is no longer part of the blend.
        let mid = turn.weights(at: later(fadeTime * 1.5))
        #expect(mid[a] == nil && mid[b, default: 0] > 0 && mid[c, default: 0] > 0)
        #expect(turn.weights(at: later(2 * fadeTime)) == [c: 1])
    }

    @Test func aLaterChangeReplacesTheQueuedOne() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: true, at: now)
        change(&turn, to: c, fading: true, at: later(0.05))
        change(&turn, to: d, fading: true, at: later(0.1))
        #expect(turn.pending?.face == d)
        #expect(turn.needed(at: later(0.1)).contains(d))
        turn.wake(at: later(fadeTime), reduceMotion: true, flip: flip, fadeDuration: fadeTime)
        #expect(turn.pending == nil)
        #expect(turn.weights(at: later(2 * fadeTime)) == [d: 1])
    }

    @Test func aFlipQueuedBehindAFadeTurnsWhenItEnds() {
        var turn = CoverTurn(resting: .placeholder)
        change(&turn, to: a, fading: true, at: now)
        #expect(change(&turn, to: b, fading: false, at: later(0.1)) == .queued)
        #expect(turn.wake(at: later(fadeTime), reduceMotion: false, flip: flip, fadeDuration: fadeTime) == .flip)
        #expect(turn.weights(at: later(fadeTime)) == [a: 1])
        #expect(turn.weights(at: later(3)) == [b: 1])
    }

    @Test func aFlipAfterAFadeStartsFromTheFadedFace() {
        var turn = CoverTurn(resting: .placeholder)
        change(&turn, to: a, fading: true, at: now)
        let moment = later(1)
        #expect(turn.weights(at: moment) == [a: 1])
        #expect(change(&turn, to: b, fading: false, at: moment) == .flip)
        #expect(turn.weights(at: moment) == [a: 1])
        #expect(turn.incoming == nil && turn.under.isEmpty)
        #expect(turn.weights(at: later(4)) == [b: 1])
    }

    @Test func aTurnNeedsBothFacesUntilItSettles() {
        var turn = CoverTurn(resting: a)
        change(&turn, to: b, fading: false, at: now)
        #expect(turn.needed(at: later(0.05)) == [a, b])
        #expect(turn.needed(at: turn.settleDate) == [b])
        var fading = CoverTurn(resting: a)
        change(&fading, to: b, fading: true, at: now)
        #expect(fading.needed(at: later(0.1)) == [a, b])
        #expect(fading.needed(at: later(fadeTime)) == [b])
    }
}

@Suite("Artwork retention")
struct ArtworkRetentionTests {
    @Test func theNewestThreeAreKept() {
        var retention = ArtworkRetention()
        for id in ["a", "b", "c"] { #expect(retention.stored(id, protecting: []).isEmpty) }
        #expect(retention.stored("d", protecting: []) == ["a"])
        #expect(retention.order == ["b", "c", "d"])
    }

    // From review: start at A and skip through B, C and D before A has turned edge-on.
    @Test func rapidSkipsNeverEvictAFaceStillOnScreen() {
        let flip = MotionSystem().spring(.flip)
        var retention = ArtworkRetention()
        var turn = CoverTurn(resting: .artwork("a"))
        var shown = "a"
        _ = retention.stored("a", protecting: ["a"])
        var time = now
        for id in ["b", "c", "d"] {
            time = time.addingTimeInterval(0.03)
            let pinned = Set(turn.needed(at: time).compactMap(\.artworkID))
            let evicted = retention.stored(id, protecting: pinned.union([shown, id]))
            #expect(!evicted.contains("a"), "evicted \(evicted) storing \(id)")
            for face in turn.weights(at: time).keys {
                #expect(!evicted.contains(face.artworkID ?? ""))
            }
            turn.change(to: .artwork(id), reduceMotion: false, flip: flip, fadeDuration: MotionSystem.artworkCrossFade, at: time)
            shown = id
        }
        #expect(turn.weights(at: time) == [.artwork("a"): 1])
        #expect(retention.order.contains("a"))
        // Once the turn settles, `a` is no longer needed and can go when the next cover arrives.
        let settled = Set(turn.needed(at: turn.settleDate).compactMap(\.artworkID))
        #expect(settled == ["d"])
        #expect(retention.stored("e", protecting: settled.union(["e"])).contains("a"))
    }
}
