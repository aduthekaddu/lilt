import Testing
@testable import LiltCore

@Suite("Row drag")
struct RowDragTests {
    @Test func aRowFollowsThePointerAndTakesThePlaceItIsMostlyOver() {
        var drag = RowDrag(row: 1, of: 5, rowHeight: 40)
        #expect(drag.slot == 1 && drag.offset == 40)
        drag.move(by: 15)
        #expect(drag.offset == 55)
        #expect(drag.slot == 1)
        drag.move(by: 25)
        #expect(drag.slot == 2)
        // A fast pointer passes several rows between two reports.
        drag.move(by: 110)
        #expect(drag.slot == 4)
        drag.move(by: -39)
        #expect(drag.slot == 0)
    }

    @Test func aTremblingHandDoesNotSwapRowsBackAndForth() {
        var drag = RowDrag(row: 0, of: 3, rowHeight: 40)
        drag.move(by: 24)
        #expect(drag.slot == 1)
        for translation in [19.0, 21, 18, 22] {
            drag.move(by: translation)
            #expect(drag.slot == 1)
        }
        drag.move(by: 15)
        #expect(drag.slot == 0)
    }

    @Test func pastTheEndsItGoesOnlyALittleWay() {
        var drag = RowDrag(row: 1, of: 3, rowHeight: 40)
        drag.move(by: 1000)
        #expect(drag.slot == 2)
        #expect(drag.offset > 80 && drag.offset < 120)
        drag.move(by: -1000)
        #expect(drag.slot == 0)
        #expect(drag.offset < 0 && drag.offset > -40)
    }

    @Test func theOthersLeaveItItsPlaceWhereverTheListHasIt() {
        var drag = RowDrag(row: 2, of: 4, rowHeight: 40)
        #expect([0, 1, 3].map { drag.place(of: $0, held: 2) } == [0, 1, 3])
        drag.move(by: -80)
        #expect(drag.slot == 0)
        // The list still has it third, or has taken it to the second place only, or to the first.
        #expect([0, 1, 3].map { drag.place(of: $0, held: 2) } == [1, 2, 3])
        #expect([0, 2, 3].map { drag.place(of: $0, held: 1) } == [1, 2, 3])
        #expect([1, 2, 3].map { drag.place(of: $0, held: 0) } == [1, 2, 3])
        drag.move(by: 40)
        #expect([0, 1, 2].map { drag.place(of: $0, held: 3) } == [0, 1, 2])
        #expect([0, 1, 3].map { drag.place(of: $0, held: 2) } == [0, 1, 2])
    }

    @Test func theOnlyRowStays() {
        var drag = RowDrag(row: 0, of: 1, rowHeight: 40)
        drag.move(by: 60)
        #expect(drag.slot == 0)
    }
}
