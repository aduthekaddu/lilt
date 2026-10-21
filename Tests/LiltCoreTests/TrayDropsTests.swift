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

    @Test func aTicketFromAnotherInstanceNeverCompletesADrop() {
        var first = TrayDrops()
        first.present()
        let stale = first.accept()
        var second = TrayDrops()
        second.present()
        let fresh = second.accept()
        #expect(stale != fresh && stale.drop != fresh.drop)
        // The earlier instance's ticket matches nothing here, even with the same presentation.
        let loaded = second.finishLoading(stale)
        let completed = second.complete(stale)
        #expect(!loaded && !completed)
        #expect(second.inFlight == [fresh.drop] && second.loading == [fresh.drop])
        let own = second.complete(fresh)
        #expect(own)
    }

    @Test func aTimedOutDropIgnoresFilesThatArriveLate() {
        var drops = TrayDrops()
        drops.present()
        let ticket = drops.accept()
        #expect(drops.loading == [ticket.drop])
        // The time limit ends the loading and the drop completes as a failure on its tray.
        let timedOut = drops.finishLoading(ticket)
        #expect(timedOut)
        let shown = drops.complete(ticket)
        #expect(shown)
        // The files arriving afterwards do nothing.
        let late = drops.finishLoading(ticket)
        #expect(!late)
        #expect(drops.inFlight.isEmpty && drops.loading.isEmpty)
    }

    @Test func filesThatArriveInTimeStopTheTimeLimit() {
        var drops = TrayDrops()
        drops.present()
        let ticket = drops.accept()
        let delivered = drops.finishLoading(ticket)
        #expect(delivered)
        let limit = drops.finishLoading(ticket)
        #expect(!limit)
        // The action is still in flight until it completes.
        #expect(drops.inFlight == [ticket.drop])
        let shown = drops.complete(ticket)
        #expect(shown)
    }
}

@Suite("Tray presence")
struct TrayPresenceTests {
    @Test func aHideCancelsTheRevealOfAnEarlierShow() {
        var presence = TrayPresence()
        let shown = presence.show()
        let hidden = presence.hide()
        #expect(!presence.isCurrent(shown))
        #expect(presence.isCurrent(hidden))
        #expect(!presence.isShown)
    }

    @Test func aShowCancelsTheOrderOutOfAnEarlierHide() {
        var presence = TrayPresence()
        _ = presence.show()
        let hidden = presence.hide()
        let shown = presence.show()
        #expect(!presence.isCurrent(hidden))
        #expect(presence.isCurrent(shown))
        #expect(presence.isShown)
    }

    @Test func hidingLeavesAcceptedDropsToComplete() {
        var presence = TrayPresence()
        var drops = TrayDrops()
        _ = presence.show()
        drops.present()
        let ticket = drops.accept()
        _ = presence.hide()
        let delivered = drops.finishLoading(ticket)
        #expect(delivered)
        let completed = drops.complete(ticket)
        #expect(completed)
        #expect(drops.inFlight.isEmpty)
    }
}
