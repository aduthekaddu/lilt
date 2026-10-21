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
    private func change(_ turn: inout CoverTurn, to face: ArtworkHold.Face, fading: Bool, at time: Date) -> CoverTurn.Outcome {
        turn.change(to: face, prefersFade: fading, flip: flip, fadeDuration: fadeTime, at: time)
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

    @Test func theSpringEstimateMatchesTheStepResponse() {
        for t in stride(from: 0.0, to: 1.5, by: 0.05) {
            for spring in [flip, MotionSystem.base(.open), SpringSpec(response: 0.4, dampingRatio: 1.3)] {
                #expect(abs(1 + spring.released(offset: -1, velocity: 0, after: t).offset - spring.value(at: t)) < 1e-9)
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

    /// Plays `deliveries` (seconds after start, cover) as the view would: each change at its time,
    /// a queued change started when the running fade ends. Samples every 60 Hz frame and returns
    /// the frames and the largest change in any face's weight from one frame to the next.
    private func play(_ deliveries: [(Double, ArtworkHold.Face)], from start: ArtworkHold.Face)
        -> (frames: [[ArtworkHold.Face: Double]], largestStep: Double, turn: CoverTurn) {
        var turn = CoverTurn(resting: start)
        var queue = deliveries
        var frames: [[ArtworkHold.Face: Double]] = []
        var largest = 0.0
        let step = 0.0005
        let frame = 1.0 / 60
        var nextFrame = 0.0
        for i in 0...Int(2 / step) {
            let t = Double(i) * step
            let time = later(t)
            while let first = queue.first, first.0 <= t + 1e-12 {
                queue.removeFirst()
                let before = turn.weights(at: time)
                change(&turn, to: first.1, fading: true, at: time)
                // A change never alters what is on screen at the moment it arrives.
                #expect(close(turn.weights(at: time), before, 1e-9), "change at \(first.0)")
            }
            if turn.pending != nil, let end = turn.fadeEnd, time >= end {
                let before = turn.weights(at: time)
                #expect(turn.startPending(at: time) == .fade)
                #expect(close(turn.weights(at: time), before, 1e-9), "queued change started at \(t)")
            }
            // Never more than the composite a fade started from and the face fading in.
            #expect(turn.under.count <= 1)
            if t + 1e-12 >= nextFrame {
                let weights = turn.weights(at: time)
                if let last = frames.last {
                    for face in Set(last.keys).union(weights.keys) {
                        largest = max(largest, abs(weights[face, default: 0] - last[face, default: 0]))
                    }
                }
                frames.append(weights)
                nextFrame += frame
            }
        }
        return (frames, largest, turn)
    }

    // The case from the second review: with Reduce Motion, four covers inside one fade's length.
    @Test func reviewedFadeSequenceStaysContinuous() {
        let run = play([(0, b), (0.125, c), (0.1875, d), (0.25, e)], from: a)
        #expect(run.largestStep > 0.02 && run.largestStep <= largestFrameStep + 1e-9)
        // The bound is far below the 23 % a dropped layer used to jump by.
        #expect(largestFrameStep < 0.15)
        #expect(run.frames.last == [e: 1])
        // `c` was replaced while it waited, so it never reached the screen.
        #expect(run.frames.allSatisfy { $0[c] == nil })
    }

    @Test func fasterFadeSequenceStaysContinuous() {
        let faces = [b, c, d, e, a, b, c, d]
        let run = play(faces.enumerated().map { (Double($0.offset) * 0.03, $0.element) }, from: a)
        #expect(run.largestStep > 0.02 && run.largestStep <= largestFrameStep + 1e-9)
        #expect(run.frames.last == [d: 1])
        #expect(run.turn.pending == nil)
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
        #expect(turn.startPending(at: later(0.2)) == nil)
        #expect(turn.weights(at: later(fadeTime)) == [b: 1])
        #expect(turn.startPending(at: later(fadeTime)) == .fade)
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
        #expect(turn.startPending(at: later(fadeTime)) == .fade)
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
        turn.startPending(at: later(fadeTime))
        #expect(turn.pending == nil)
        #expect(turn.weights(at: later(2 * fadeTime)) == [d: 1])
    }

    @Test func aFlipQueuedBehindAFadeTurnsWhenItEnds() {
        var turn = CoverTurn(resting: .placeholder)
        change(&turn, to: a, fading: true, at: now)
        #expect(change(&turn, to: b, fading: false, at: later(0.1)) == .queued)
        #expect(turn.startPending(at: later(fadeTime)) == .flip)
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
            turn.change(to: .artwork(id), prefersFade: false, flip: flip, fadeDuration: MotionSystem.artworkCrossFade, at: time)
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
