import Foundation
import Testing
@testable import LiltCore

@Suite("A piece in the hand and on its way")
struct PieceMotionTests {
    private static let edge = NotchEdge(left: -80, right: 80, y: 32, display: CGRect(x: -720, y: 0, width: 1440, height: 900))
    private static let frame = 1.0 / 60

    private func pulled(at press: CGPoint = CGPoint(x: 0, y: 16)) -> PieceMotion {
        PieceMotion(pulledAt: press, from: Self.edge, motion: MotionSystem())
    }

    /// Moves the hand down by `speed` points a second. Returns how the piece moved in every frame.
    private func pull(_ piece: inout PieceMotion, from: CGPoint, by distance: Double, over time: Double) -> [PieceMotion.Change] {
        let frames = Int(time / Self.frame)
        return (1...frames).compactMap { index in
            piece.move(to: CGPoint(x: from.x, y: from.y + distance * Double(index) / Double(frames)))
            return piece.advance(by: Self.frame)
        }
    }

    @Test func aPieceLeavesTheNotchWhenTheHandCrossesToTheDisplayAbove() {
        var piece = pulled()
        piece.move(to: CGPoint(x: 0, y: -1))
        #expect(piece.advance(by: Self.frame) == .parted)
        piece.move(to: CGPoint(x: 0, y: -400))
        _ = piece.advance(by: Self.frame)
        #expect(piece.state == .held)
    }

    @Test func aShortPullGoesBackIntoTheNotch() {
        var piece = pulled()
        #expect(pull(&piece, from: CGPoint(x: 0, y: 16), by: 100, over: 0.3).isEmpty)
        #expect(piece.state == .tied)
        piece.sendHome()
        for _ in 0..<60 where !piece.isSwallowed { _ = piece.advance(by: Self.frame) }
        #expect(piece.isSwallowed)
    }

    @Test func aLongPullPartsTheNeckOnce() {
        var piece = pulled()
        #expect(pull(&piece, from: CGPoint(x: 0, y: 16), by: 220, over: 0.5) == [.parted])
        #expect(piece.state == .held)
    }

    @Test func aPieceStaysShortOfTheHandUntilItIsFree() {
        var piece = pulled()
        _ = pull(&piece, from: CGPoint(x: 0, y: 16), by: 130, over: 2)
        #expect(piece.center.y < 146 - 20)
        _ = pull(&piece, from: CGPoint(x: 0, y: 146), by: 40, over: 0.2)
        for _ in 0..<60 { _ = piece.advance(by: Self.frame) }
        #expect(abs(piece.center.y - 186) < 0.5)
    }

    /// Between two frames a piece never goes further than its speed or the hand's explains, whatever happens to it.
    @Test func nothingThatHappensMakesItJump() {
        var random = SeededRandom(seed: 7)
        for run in 0..<200 {
            var piece = pulled(at: CGPoint(x: Double.random(in: -90...90, using: &random), y: Double.random(in: 4...180, using: &random)))
            var hand = piece.center, speed = CGPoint.zero
            for step in 0..<240 {
                if step % 20 == 0 { speed = CGPoint(x: Double.random(in: -900...900, using: &random), y: Double.random(in: -900...1200, using: &random)) }
                hand = CGPoint(x: hand.x + speed.x * Self.frame, y: max(2, hand.y + speed.y * Self.frame))
                switch Int.random(in: 0..<60, using: &random) {
                case 0: piece.place(at: CGPoint(x: Double.random(in: -600...600, using: &random), y: Double.random(in: 80...800, using: &random)))
                case 1: piece.sendHome()
                case 2, 3: piece.grab(at: hand); hand = CGPoint(x: hand.x, y: hand.y)
                default: break
                }
                let before = piece.center, reach = piece.velocity.length
                piece.move(to: hand)
                _ = piece.advance(by: Self.frame)
                let moved = (piece.center - before).length
                #expect(moved < (reach + 2 * speed.length) * Self.frame + 48, "run \(run), step \(step)")
                #expect(piece.center.x.isFinite && piece.center.y.isFinite && piece.scale > 0)
            }
        }
    }

    @Test func aPieceCaughtInFlightStaysWhereItIsCaught() {
        var piece = PieceMotion(restingAt: CGPoint(x: 400, y: 400), near: Self.edge, motion: MotionSystem())
        piece.place(at: CGPoint(x: -400, y: 700))
        for _ in 0..<6 { _ = piece.advance(by: Self.frame) }
        let caught = piece.center
        #expect((caught - CGPoint(x: 400, y: 400)).length > 50)
        piece.grab(at: CGPoint(x: caught.x + 10, y: caught.y + 5))
        piece.move(to: CGPoint(x: caught.x + 10, y: caught.y + 5))
        for _ in 0..<60 { _ = piece.advance(by: Self.frame) }
        #expect((piece.center - caught).length < 0.5)
    }

    @Test func aPieceThatIsBroughtBackIsTiedAgainAndDoesNotFlicker() {
        var piece = PieceMotion(restingAt: CGPoint(x: 0, y: 300), near: Self.edge, motion: MotionSystem())
        piece.grab(at: CGPoint(x: 0, y: 300))
        #expect(pull(&piece, from: CGPoint(x: 0, y: 300), by: -215, over: 0.5) == [.joined])
        // A hand that trembles where the notch took hold.
        var changes = 0
        for index in 0..<60 {
            piece.move(to: CGPoint(x: 0, y: 88 + (index.isMultiple(of: 2) ? 6.0 : -6.0)))
            if piece.advance(by: Self.frame) != nil { changes += 1 }
        }
        #expect(changes == 0)
        #expect(piece.state == .tied)
    }

    @Test func aRestingPieceNeedsNoMoreFrames() {
        var piece = PieceMotion(restingAt: CGPoint(x: 300, y: 300), near: Self.edge, motion: MotionSystem())
        #expect(piece.isSettled)
        piece.place(at: CGPoint(x: 500, y: 600))
        #expect(!piece.isSettled)
        for _ in 0..<120 { _ = piece.advance(by: Self.frame) }
        #expect(piece.isSettled)
        #expect(piece.center.x.rounded() == 500)
    }

    /// Pulled out of an open page, it starts far from the notch and still needs a real pull.
    @Test func aPullThatStartsLowOnAPageIsNotLooseAtOnce() {
        var piece = pulled(at: CGPoint(x: 60, y: 180))
        #expect(piece.advance(by: Self.frame) == nil)
        #expect(pull(&piece, from: CGPoint(x: 60, y: 180), by: 20, over: 0.2).isEmpty)
        #expect(pull(&piece, from: CGPoint(x: 60, y: 200), by: 80, over: 0.2) == [.parted])
    }

    @Test func theNeckIsAlwaysDrawable() {
        for x in stride(from: -200.0, through: 200, by: 25) {
            for y in stride(from: 0.0, through: 200, by: 5) {
                var neck = PieceNeck()
                neck.tie()
                for radius in [12.0, 30] {
                    for outline in [neck.outline(from: Self.edge, to: CGPoint(x: x, y: y), radius: radius, stretch: y / 120), neck.tail(from: Self.edge, at: CGPoint(x: x, y: y), radius: radius)].compactMap({ $0 }) {
                        for step in outline {
                            let points: [CGPoint] = switch step {
                            case .move(let a), .line(let a): [a]
                            case .curve(let a, let b, let c): [a, b, c]
                            }
                            for point in points {
                                #expect(point.x.isFinite && point.y.isFinite, "\(x) \(y)")
                                #expect(abs(point.x) < 320 && abs(point.y) < 260, "\(x) \(y)")
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 31)
    }
}
