import Testing
@testable import LiltCore

@Suite("Tray drops")
struct TrayDropsTests {
    @Test func aDropOnTheCurrentTrayShowsItsResult() {
        var drops = TrayDrops()
        drops.present()
        let ticket = drops.accept()
        #expect(drops.inFlight == [ticket.drop])
        let shown1 = drops.complete(ticket)
        #expect(shown1)
        #expect(drops.inFlight.isEmpty)
    }

    @Test func aResummonedTrayStillCompletesTheEarlierDrop() {
        var drops = TrayDrops()
        drops.present()
        let early = drops.accept()
        drops.present()
        let late = drops.accept()
        // The earlier drop is still in flight and completes, but its result is not shown on the new tray.
        #expect(drops.inFlight == [early.drop, late.drop])
        #expect(!drops.isCurrent(early))
        let shown2 = drops.complete(early)
        #expect(!shown2)
        let shown3 = drops.complete(late)
        #expect(shown3)
        #expect(drops.inFlight.isEmpty)
    }

    @Test func eachDropCompletesOnce() {
        var drops = TrayDrops()
        drops.present()
        let a = drops.accept()
        let b = drops.accept()
        #expect(a != b)
        let shown4 = drops.complete(a)
        #expect(shown4)
        let shown5 = drops.complete(a)
        #expect(!shown5)
        let shown6 = drops.complete(b)
        #expect(shown6)
    }
}
