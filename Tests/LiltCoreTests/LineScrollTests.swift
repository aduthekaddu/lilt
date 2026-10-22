import Foundation
import Testing
@testable import LiltCore

@Suite("Scrolling a long line")
struct LineScrollTests {
    @Test func aLineThatFitsNeverMoves() {
        let line = LineScroll(overflow: 0)
        #expect(!line.moves)
        #expect(line.offset(at: 0, reduceMotion: false) == 0)
        #expect(line.offset(at: 10, reduceMotion: false) == 0)
        // A fraction of a point past the frame is not worth a scroll.
        #expect(!LineScroll(overflow: 0.4).moves)
    }

    @Test func reduceMotionKeepsTheEllipsis() {
        let line = LineScroll(overflow: 120)
        for time in [0, 1.5, 4, 9, 30] as [Double] {
            #expect(line.offset(at: time, reduceMotion: true) == 0)
        }
    }

    @Test func itRestsThenShowsTheEndThenReturns() {
        let line = LineScroll(overflow: 90) // 90 / 30 = 3 s of travel
        #expect(line.travel == 3)
        #expect(line.cycle == 1.5 + 3 + 1.5 + 3)
        // The first rest: nothing moves.
        #expect(line.offset(at: 0, reduceMotion: false) == 0)
        #expect(line.offset(at: 1.4, reduceMotion: false) == 0)
        // Part way along the way out, then fully at the end.
        let midway = line.offset(at: 1.5 + 1.5, reduceMotion: false)
        #expect(midway > 20 && midway < 70)
        #expect(line.offset(at: 1.5 + 3, reduceMotion: false) == 90)
        // The pause at the far end.
        #expect(line.offset(at: 1.5 + 3 + 1, reduceMotion: false) == 90)
        // Back at the start, and it stays there until the next pass.
        #expect(line.offset(at: line.cycle, reduceMotion: false) == 0)
        #expect(line.offset(at: line.cycle + 1.4, reduceMotion: false) == 0)
        #expect(line.offset(at: line.cycle + 1.5 + 3, reduceMotion: false) == 90)
    }

    @Test func aShortOverflowStillMovesGently() {
        let line = LineScroll(overflow: 12)
        #expect(line.travel == LineScroll.minimumTravel)
        #expect(line.cycle >= 5)
        #expect(line.offset(at: 1.5 + line.travel, reduceMotion: false) == 12)
    }

    @Test func aVeryLongLineDoesNotCrawl() {
        let line = LineScroll(overflow: 1_000)
        #expect(line.travel == LineScroll.maximumTravel)
    }
}
