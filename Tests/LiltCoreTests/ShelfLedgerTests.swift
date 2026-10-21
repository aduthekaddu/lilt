import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func item(_ name: String) -> ShelfItem {
    ShelfItem(path: "/tmp/\(name)", name: name, isDirectory: false)
}

private func path(_ name: String) -> String { "/tmp/\(name)" }

/// Drives a ledger and records what it asked for, the way `ShelfSource` does.
private struct Harness {
    var ledger = ShelfLedger()
    var now = t0
    var effects: [ShelfEffect] = []

    @discardableResult
    mutating func send(_ event: ShelfEvent) -> [ShelfEffect] {
        let produced = ledger.reduce(event, now: now)
        effects += produced
        return produced
    }

    /// The last paths saved, or nil if nothing was saved.
    var saved: [String]? {
        effects.reversed().lazy.compactMap { if case .save(let paths) = $0 { paths } else { nil } }.first
    }

    var names: [String] { ledger.shelf.items.map(\.name) }

    /// Asks for a revalidation and returns the check it started, if any.
    mutating func startCheck() -> (paths: [String], generation: Int)? {
        for effect in send(.revalidate) {
            if case .check(let paths, let generation) = effect { return (paths, generation) }
        }
        return nil
    }

    /// Asks for a revalidation that must start a check.
    mutating func check() throws -> (paths: [String], generation: Int) {
        guard let check = startCheck() else {
            Issue.record("no check started")
            throw Missing()
        }
        return check
    }

    /// Asks for a revalidation that must not start a check.
    mutating func noCheckStarts() -> Bool {
        startCheck() == nil
    }

    /// Launches with saved paths and returns the restore's generation.
    mutating func restore(_ names: [String]) throws -> Int {
        for effect in send(.launch(saved: names.map(path))) {
            if case .restore(_, let generation) = effect { return generation }
        }
        Issue.record("no restore started")
        throw Missing()
    }
}

private struct Missing: Error {}

@Suite("Shelf ledger")
struct ShelfLedgerTests {
    @Test func aRestoreMergesUnderDropsAndSavesOnce() throws {
        var h = Harness()
        let restore = try h.restore(["a", "b"])
        h.send(.drop([item("c")]))
        #expect(h.saved == nil)
        h.send(.restoreReturned(generation: restore, found: [item("a"), item("b")]))
        #expect(h.names == ["a", "b", "c"])
        #expect(h.saved == ["a", "b", "c"].map(path))
        #expect(!h.ledger.isRestoring)
    }

    @Test func clearDuringARestoreSavesAtOnceAndIgnoresTheRestore() throws {
        var h = Harness()
        let restore = try h.restore(["a", "b"])
        h.send(.clear)
        #expect(h.saved == [])
        #expect(!h.ledger.isRestoring)
        // A drop after the Clear saves straight away, without waiting for the restore.
        h.send(.drop([item("c")]))
        #expect(h.saved == [path("c")])
        let late = h.send(.restoreReturned(generation: restore, found: [item("a"), item("b")]))
        #expect(late == [.ignored(.restore(generation: restore))])
        #expect(h.names == ["c"])
    }

    @Test func aFileRemovedByHandDuringARestoreStaysGone() throws {
        var h = Harness()
        let restore = try h.restore(["a", "b"])
        h.send(.drop([item("a")]))
        h.send(.remove(path: path("a")))
        h.send(.restoreReturned(generation: restore, found: [item("a"), item("b")]))
        #expect(h.names == ["b"])
    }

    @Test func aFileRevalidationRemovesDuringARestoreStaysGone() throws {
        var h = Harness()
        let restore = try h.restore(["a", "b"])
        h.send(.drop([item("a")]))
        let check = try h.check()
        #expect(check.paths == [path("a")])
        h.send(.checkReturned(generation: check.generation, present: []))
        #expect(h.names.isEmpty)
        // The restore's own check ran before the file went away.
        h.send(.restoreReturned(generation: restore, found: [item("a"), item("b")]))
        #expect(h.names == ["b"])
        #expect(h.saved == [path("b")])
    }

    @Test func aFileDroppedAgainDuringARestoreIsKept() throws {
        var h = Harness()
        let restore = try h.restore(["a"])
        h.send(.drop([item("a")]))
        h.send(.remove(path: path("a")))
        h.send(.drop([item("a")]))
        h.send(.restoreReturned(generation: restore, found: []))
        #expect(h.names == ["a"])
    }

    @Test func aCheckRemovesMissingFiles() throws {
        var h = Harness()
        h.send(.drop([item("a"), item("b")]))
        let check = try h.check()
        let effects = h.send(.checkReturned(generation: check.generation, present: [path("b")]))
        #expect(h.names == ["b"])
        #expect(effects.contains(.save([path("b")])))
    }

    @Test func aFileDroppedAgainDuringACheckSurvivesItsResult() throws {
        var h = Harness()
        h.send(.drop([item("a"), item("b")]))
        let check = try h.check()
        // The check saw neither file; then "a" is dropped again (nothing on the shelf changes).
        let quiet = h.send(.drop([item("a")]))
        #expect(quiet.isEmpty)
        h.send(.checkReturned(generation: check.generation, present: []))
        #expect(h.names == ["a"])
    }

    @Test func aFileRemovedAndDroppedAgainDuringACheckSurvivesItsResult() throws {
        var h = Harness()
        h.send(.drop([item("a")]))
        let check = try h.check()
        h.send(.remove(path: path("a")))
        h.send(.drop([item("a")]))
        h.send(.checkReturned(generation: check.generation, present: []))
        #expect(h.names == ["a"])
    }

    @Test func oneLiveCheckAtATime() throws {
        var h = Harness()
        h.send(.drop([item("a")]))
        _ = try h.check()
        let none = h.noCheckStarts()
        #expect(none)
    }

    @Test func aStaleResultIsIgnored() throws {
        var h = Harness()
        h.send(.drop([item("a"), item("b")]))
        let check = try h.check()
        h.now += ShelfLedger.checkTimeout
        h.send(.checkTimedOut(generation: check.generation))
        let late = h.send(.checkReturned(generation: check.generation, present: []))
        #expect(late == [.ignored(.check(generation: check.generation))])
        #expect(h.names == ["a", "b"])
    }

    @Test func aHungCheckQuarantinesItsFilesSoOthersAreStillChecked() throws {
        var h = Harness()
        h.send(.drop([item("dead")]))
        let hung = try h.check()
        h.now += ShelfLedger.checkTimeout
        h.send(.checkTimedOut(generation: hung.generation))
        #expect(h.ledger.quarantined == [path("dead"): hung.generation])
        h.send(.drop([item("a")]))
        // The next check skips the quarantined file instead of retrying the same batch.
        let next = try h.check()
        #expect(next.paths == [path("a")])
        h.send(.checkReturned(generation: next.generation, present: [path("a")]))
        // Capacity is back: one stale check outstanding, room for one more.
        let again = try h.check()
        #expect(again.paths == [path("a")])
    }

    @Test func neverMoreThanTwoChecksOutstanding() throws {
        var h = Harness()
        h.send(.drop([item("a")]))
        let first = try h.check()
        h.now += ShelfLedger.checkTimeout
        h.send(.checkTimedOut(generation: first.generation))
        h.send(.drop([item("b")]))
        let second = try h.check()
        h.now += ShelfLedger.checkTimeout
        h.send(.checkTimedOut(generation: second.generation))
        h.send(.drop([item("c")]))
        #expect(h.ledger.outstandingChecks == 2)
        let none = h.noCheckStarts()
        #expect(none)
        // When a hung check finally returns, a new one may start.
        h.send(.checkReturned(generation: first.generation, present: [path("a")]))
        let third = try h.check()
        #expect(third.paths == [path("a"), path("c")])
    }

    @Test func quarantineLiftsWhenTheHungCheckReturns() throws {
        var h = Harness()
        h.send(.drop([item("a")]))
        let hung = try h.check()
        h.now += ShelfLedger.checkTimeout
        h.send(.checkTimedOut(generation: hung.generation))
        let none = h.noCheckStarts() // everything is quarantined
        #expect(none)
        h.send(.checkReturned(generation: hung.generation, present: []))
        #expect(h.ledger.quarantined.isEmpty)
        #expect(h.names == ["a"]) // the stale result itself is ignored
        let next = try h.check()
        #expect(next.paths == [path("a")])
    }

    @Test func quarantineLiftsWhenTheFileIsRemoved() throws {
        var h = Harness()
        h.send(.drop([item("a"), item("b")]))
        let hung = try h.check()
        h.now += ShelfLedger.checkTimeout
        h.send(.checkTimedOut(generation: hung.generation))
        h.send(.remove(path: path("a")))
        #expect(h.ledger.quarantined == [path("b"): hung.generation])
        h.send(.clear)
        #expect(h.ledger.quarantined.isEmpty)
    }

    @Test func anOverdueCheckGoesStaleEvenWithoutItsWatchdog() throws {
        var h = Harness()
        h.send(.drop([item("dead")]))
        let hung = try h.check()
        h.send(.drop([item("a")]))
        h.now += ShelfLedger.checkTimeout - 1
        let none = h.noCheckStarts()
        #expect(none)
        h.now += 1
        let next = try h.check()
        #expect(next.paths == [path("a")])
        #expect(h.ledger.quarantined == [path("dead"): hung.generation])
    }

    @Test func anEarlyWatchdogForAFinishedCheckDoesNothing() throws {
        var h = Harness()
        h.send(.drop([item("a")]))
        let check = try h.check()
        h.send(.checkReturned(generation: check.generation, present: [path("a")]))
        let quiet = h.send(.checkTimedOut(generation: check.generation))
        #expect(quiet.isEmpty)
        #expect(h.ledger.quarantined.isEmpty)
    }

    @Test func dropsDedupeAndKeepTheNewest() {
        var h = Harness()
        let names = (0..<(ShelfContent.maximumItems + 5)).map { "f\($0)" }
        h.send(.drop(names.map(item)))
        h.send(.drop([item("f10")]))
        #expect(h.ledger.shelf.items.count == ShelfContent.maximumItems)
        #expect(h.names.first == "f5")
        #expect(h.names.last == names.last)
    }

    @Test func everyAcceptedDropBumpsTheRevision() {
        var h = Harness()
        h.send(.drop([item("a")]))
        let before = h.ledger.revision
        let quiet = h.send(.drop([item("a")]))
        #expect(quiet.isEmpty)
        #expect(h.ledger.revision > before)
    }

    @Test func anEmptyShelfEndsTheActivity() {
        var h = Harness()
        let dropped = h.send(.drop([item("a")]))
        #expect(dropped == [.save([path("a")]), .publish(ShelfContent(items: [item("a")]))])
        let removed = h.send(.remove(path: path("a")))
        #expect(removed == [.save([]), .end])
    }
}
