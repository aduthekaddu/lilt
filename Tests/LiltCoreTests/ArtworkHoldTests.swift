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

@Suite("Cover turns")
struct CoverTurnTests {
    private let a = ArtworkHold.Face.artwork("a")
    private let b = ArtworkHold.Face.artwork("b")
    private let c = ArtworkHold.Face.artwork("c")
    private let flip = MotionSystem().spring(.flip)

    @Test func aTurnShowsTheOldFaceThenTheNewOne() {
        var turn = CoverTurn(resting: a)
        turn.turn(to: b, fading: false, from: 0, at: now)
        #expect(turn.angle == 180)
        #expect(turn.faces(at: 0).from == a)
        #expect(turn.faces(at: 0).to == b)
        #expect(turn.faces(at: 180).from == b)
        #expect(CoverTurn.visibleHalfTurn(at: 80) == 0)
        #expect(CoverTurn.visibleHalfTurn(at: 100) == 1)
    }

    @Test func consecutiveTurnsAlternateFaces() {
        var turn = CoverTurn(resting: a)
        turn.turn(to: b, fading: false, from: 0, at: now)
        turn.turn(to: c, fading: false, from: 180, at: now.addingTimeInterval(2))
        #expect(turn.angle == 360)
        #expect(turn.faces(at: 180).from == b)
        #expect(turn.faces(at: 180).to == c)
        #expect(turn.faces(at: 360).from == c)
    }

    @Test func turnInterruptedEarlyKeepsTheVisibleFace() {
        var turn = CoverTurn(resting: a)
        turn.turn(to: b, fading: false, from: 0, at: now)
        let onScreen = turn.onScreenAngle(at: now.addingTimeInterval(0.05), spring: flip)
        #expect(onScreen > 0 && onScreen < 90)
        turn.turn(to: c, fading: false, from: onScreen, at: now.addingTimeInterval(0.05))
        // `a` is still showing and stays; `c` takes the place `b` was turning into.
        #expect(turn.angle == 180)
        #expect(turn.faces(at: onScreen).from == a)
        #expect(turn.faces(at: onScreen).to == c)
    }

    @Test func aTurnInterruptedLateKeepsTheVisibleFace() {
        var turn = CoverTurn(resting: a)
        turn.turn(to: b, fading: false, from: 0, at: now)
        let onScreen = turn.onScreenAngle(at: now.addingTimeInterval(0.3), spring: flip)
        #expect(onScreen > 90 && onScreen < 180)
        turn.turn(to: c, fading: false, from: onScreen, at: now.addingTimeInterval(0.3))
        // `b` has turned in and stays on screen; `c` follows it.
        #expect(turn.angle == 360)
        let faces = turn.faces(at: onScreen)
        #expect(faces.to == b && faces.progress >= 0.5)
        #expect(turn.faces(at: 180).to == c)
    }

    @Test func theEstimateArrivesAtTheTarget() {
        var turn = CoverTurn(resting: a)
        turn.turn(to: b, fading: false, from: 0, at: now)
        #expect(abs(turn.onScreenAngle(at: now.addingTimeInterval(3), spring: flip) - 180) < 0.01)
    }
}
