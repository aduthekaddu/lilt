import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func item(_ name: String) -> ShelfItem {
    ShelfItem(path: "/tmp/\(name)", name: name, isDirectory: false)
}

private func path(_ name: String) -> String { "/tmp/\(name)" }

private struct Missing: Error {}

/// Drives a ledger and records what it asked for, the way `ShelfSource` does. Checks are kept
/// by path until the test answers them.
private final class Harness {
    var ledger = ShelfLedger()
    var now = t0
    var effects: [ShelfEffect] = []
    /// Generations of the checks the ledger asked for and the test has not answered.
    var pending: [String: Int] = [:]

    @discardableResult
    func send(_ event: ShelfEvent) -> [ShelfEffect] {
        let produced = ledger.reduce(event, now: now)
        effects += produced
        for case .check(let path, let generation) in produced {
            if pending[path] != nil { Issue.record("a second check of \(path) while one is in flight") }
            pending[path] = generation
        }
        return produced
    }

    /// The last paths saved, or nil if nothing was saved.
    var saved: [String]? {
        effects.reversed().lazy.compactMap { if case .save(let paths) = $0 { paths } else { nil } }.first
    }

    var names: [String] { ledger.shelf.items.map(\.name) }

    /// Asks for a revalidation and returns the names of the files it started checking.
    func revalidate() -> [String] {
        Self.started(send(.revalidate))
    }

    /// The names of the files whose checks `effects` started.
    static func started(_ effects: [ShelfEffect]) -> [String] {
        effects.compactMap {
            if case .check(let path, _) = $0 { (path as NSString).lastPathComponent } else { nil }
        }
    }

    /// Answers the check in flight for `name`: the file exists or it does not.
    @discardableResult
    func answer(_ name: String, exists: Bool) throws -> [ShelfEffect] {
        guard let generation = pending.removeValue(forKey: path(name)) else {
            Issue.record("no check of \(name) in flight")
            throw Missing()
        }
        return send(.checkReturned(path: path(name), generation: generation, found: exists ? item(name) : nil))
    }

    /// Fires the watchdog of the check in flight for `name`.
    func timeOut(_ name: String) throws {
        guard let generation = pending[path(name)] else {
            Issue.record("no check of \(name) in flight")
            throw Missing()
        }
        now += ShelfLedger.checkTimeout
        send(.checkTimedOut(path: path(name), generation: generation))
    }

    func launch(_ names: [String]) {
        send(.launch(saved: names.map(path)))
    }
}

@Suite("Shelf ledger")
struct ShelfLedgerTests {
    // MARK: Launch restore

    @Test func aRestoreChecksEachSavedPathOnItsOwn() {
        let h = Harness()
        h.launch(["a", "b"])
        #expect(Set(h.pending.keys) == [path("a"), path("b")])
        #expect(h.ledger.isRestoring)
    }

    @Test func aRestoreMergesUnderDropsInSavedOrder() throws {
        let h = Harness()
        h.launch(["a", "b"])
        h.send(.drop([item("c")]))
        #expect(h.saved == ["a", "b", "c"].map(path))
        try h.answer("b", exists: true)
        try h.answer("a", exists: true)
        #expect(h.names == ["a", "b", "c"])
        #expect(h.saved == ["a", "b", "c"].map(path))
        #expect(!h.ledger.isRestoring)
    }

    @Test func aRestoreForgetsSavedFilesThatAreGone() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: false)
        #expect(h.saved == [path("b")])
        try h.answer("b", exists: true)
        #expect(h.names == ["b"])
        #expect(h.saved == [path("b")])
    }

    @Test func clearDuringARestoreSavesAtOnceAndIgnoresTheRestore() throws {
        let h = Harness()
        h.launch(["a", "b"])
        h.send(.clear)
        #expect(h.saved == [])
        #expect(!h.ledger.isRestoring)
        h.send(.drop([item("c")]))
        #expect(h.saved == [path("c")])
        try h.answer("a", exists: true)
        try h.answer("b", exists: true)
        #expect(h.names == ["c"])
        #expect(h.saved == [path("c")])
    }

    @Test func aFileRemovedByHandDuringARestoreStaysGone() throws {
        let h = Harness()
        h.launch(["a", "b"])
        h.send(.remove(path: path("a")))
        #expect(h.saved == [path("b")])
        try h.answer("a", exists: true)
        try h.answer("b", exists: true)
        #expect(h.names == ["b"])
    }

    @Test func aFileRevalidationRemovesDuringARestoreStaysGone() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        // "b" is still being restored; "a" is checked again and has gone.
        #expect(h.revalidate() == ["a"])
        try h.answer("a", exists: false)
        #expect(h.names.isEmpty)
        try h.answer("b", exists: true)
        #expect(h.names == ["b"])
        #expect(h.saved == [path("b")])
    }

    @Test func aFileDroppedAgainDuringARestoreIsKept() throws {
        let h = Harness()
        h.launch(["a"])
        h.send(.drop([item("a")]))
        h.send(.remove(path: path("a")))
        h.send(.drop([item("a")]))
        // The restore's check started before the drop that confirmed "a".
        try h.answer("a", exists: false)
        #expect(h.names == ["a"])
        #expect(h.saved == [path("a")])
    }

    /// Review finding 3: a hung restore must not swallow edits, nor drop saved files it has not
    /// been able to check.
    @Test func editsDuringAHungRestoreAreSavedWithTheUnconfirmedSavedPaths() throws {
        let h = Harness()
        h.launch(["a", "dead", "b"])
        try h.answer("a", exists: true)
        try h.answer("b", exists: true)
        try h.timeOut("dead")
        #expect(h.ledger.isRestoring)
        h.send(.drop([item("c")]))
        // The unconfirmed saved path keeps its saved place.
        #expect(h.saved == ["a", "dead", "b", "c"].map(path))
        h.send(.remove(path: path("b")))
        #expect(h.saved == ["a", "dead", "c"].map(path))
        #expect(h.names == ["a", "c"])
        // The next launch still has "dead" to try.
        try h.answer("dead", exists: true)
        #expect(h.names == ["a", "dead", "c"])
        #expect(!h.ledger.isRestoring)
    }

    /// Review finding 2: a check that saw "a" missing, then stalled on another path, removed "a"
    /// after the restore had found it. Checks now cover one path each and the restore's checks
    /// share the in-flight registry, so the restore's answer is the only one about "a", and the
    /// stalled neighbour's late answer affects only itself.
    @Test func aRestoreFindingIsNotUndoneByAnOlderMissingResult() throws {
        let h = Harness()
        h.launch(["a", "dead"])
        h.send(.drop([item("x")]))
        // A revalidation while the restore is pending leaves its paths to the restore's checks.
        #expect(h.revalidate() == ["x"])
        try h.answer("x", exists: true)
        try h.timeOut("dead")
        try h.answer("a", exists: true)
        #expect(h.names == ["a", "x"])
        // The stalled neighbour returns at last, missing.
        try h.answer("dead", exists: false)
        #expect(h.names == ["a", "x"])
        #expect(h.saved == ["a", "x"].map(path))
    }

    // MARK: Checks

    @Test func aCheckRemovesMissingFiles() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b")]))
        #expect(h.revalidate() == ["a", "b"])
        let effects = try h.answer("a", exists: false)
        try h.answer("b", exists: true)
        #expect(h.names == ["b"])
        #expect(effects.contains(.save([path("b")])))
    }

    @Test func aPathNeverHasTwoChecksInFlight() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        #expect(h.revalidate() == ["a"])
        #expect(h.revalidate().isEmpty)
        h.send(.drop([item("b")]))
        #expect(h.revalidate() == ["b"])
        try h.answer("a", exists: true)
        #expect(h.revalidate() == ["a"])
    }

    @Test func aFileDroppedAgainDuringACheckSurvivesItsResult() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        #expect(h.revalidate() == ["a"])
        // Nothing on the shelf changes, but the drop confirms "a" after the check started.
        #expect(h.send(.drop([item("a")])).isEmpty)
        try h.answer("a", exists: false)
        #expect(h.names == ["a"])
    }

    @Test func aFileRemovedAndDroppedAgainDuringACheckSurvivesItsResult() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        #expect(h.revalidate() == ["a"])
        h.send(.remove(path: path("a")))
        h.send(.drop([item("a")]))
        try h.answer("a", exists: false)
        #expect(h.names == ["a"])
    }

    // MARK: Hung paths

    /// Review finding 4: a hung file must not stop a healthy one beside it from being checked.
    @Test func aHealthyFileCheckedNextToAHungOneIsStillRemovedWhenItGoesMissing() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("dead")]))
        #expect(h.revalidate() == ["a", "dead"])
        try h.timeOut("dead")
        try h.answer("a", exists: true)
        #expect(h.ledger.unreachable == [path("dead")])
        // "a" is checked again and has gone; "dead" is still in flight and not asked again.
        #expect(h.revalidate() == ["a"])
        try h.answer("a", exists: false)
        #expect(h.names == ["dead"])
    }

    /// Review finding 1: removing a hung path does not end its check.
    @Test func aRemovedAndRedroppedHungPathStartsNoSecondCheck() throws {
        let h = Harness()
        h.send(.drop([item("dead")]))
        #expect(h.revalidate() == ["dead"])
        try h.timeOut("dead")
        h.send(.remove(path: path("dead")))
        h.send(.drop([item("dead")]))
        #expect(h.revalidate().isEmpty)
        #expect(h.ledger.checking == [path("dead")])
        #expect(h.ledger.unreachable == [path("dead")])
    }

    /// Review finding 1, by way of Clear.
    @Test func aClearedAndRedroppedHungPathStartsNoSecondCheck() throws {
        let h = Harness()
        h.send(.drop([item("dead"), item("b")]))
        #expect(h.revalidate() == ["dead", "b"])
        try h.timeOut("dead")
        try h.answer("b", exists: true)
        h.send(.clear)
        h.send(.drop([item("dead"), item("b")]))
        #expect(h.revalidate() == ["b"])
        #expect(h.ledger.checking == [path("dead"), path("b")])
    }

    @Test func anUnreachablePathStaysUntilItsCheckReturns() throws {
        let h = Harness()
        h.send(.drop([item("dead")]))
        #expect(h.revalidate() == ["dead"])
        try h.timeOut("dead")
        #expect(h.names == ["dead"])
        #expect(h.revalidate().isEmpty)
        // When the call finally returns, its answer counts and the path may be checked again.
        try h.answer("dead", exists: true)
        #expect(h.ledger.checking.isEmpty)
        #expect(h.ledger.unreachable.isEmpty)
        #expect(h.revalidate() == ["dead"])
        try h.answer("dead", exists: false)
        #expect(h.names.isEmpty)
    }

    @Test func anOverdueCheckIsUnreachableWithoutItsWatchdog() {
        let h = Harness()
        h.send(.drop([item("dead")]))
        #expect(h.revalidate() == ["dead"])
        h.now += ShelfLedger.checkTimeout - 1
        _ = h.revalidate()
        #expect(h.ledger.unreachable.isEmpty)
        h.now += 1
        #expect(h.revalidate().isEmpty)
        #expect(h.ledger.unreachable == [path("dead")])
    }

    @Test func anEarlyWatchdogOrADuplicateResultDoesNothing() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        #expect(h.revalidate() == ["a"])
        let g = try #require(h.pending[path("a")])
        try h.answer("a", exists: true)
        let late = h.send(.checkTimedOut(path: path("a"), generation: g))
        #expect(late.isEmpty)
        #expect(h.ledger.unreachable.isEmpty)
        let again = h.send(.checkReturned(path: path("a"), generation: g, found: nil))
        #expect(again == [.ignored(path: path("a"), generation: g)])
        #expect(h.names == ["a"])
    }

    // MARK: Admission bound

    /// Review finding: each distinct hung path kept a flight and a blocked call, with no limit.
    @Test func theAdmissionBoundHoldsAcrossDropHangClearCycles() throws {
        let h = Harness()
        let bound = ShelfLedger.maximumChecksInFlight
        for i in 0..<(bound + 3) {
            let name = "dead\(i)"
            h.send(.drop([item(name)]))
            let started = h.revalidate()
            #expect(started == (i < bound ? [name] : []))
            if !started.isEmpty { try h.timeOut(name) }
            h.send(.clear)
            #expect(h.ledger.checking.count <= bound)
        }
        #expect(h.ledger.checking.count == bound)
        // A hung call that finally returns frees its slot.
        try h.answer("dead0", exists: false)
        h.send(.drop([item("b")]))
        #expect(h.revalidate() == ["b"])
    }

    @Test func aRestoreWithMoreSavedPathsThanSlotsChecksThemAllAsSlotsFree() throws {
        let h = Harness()
        let names = (0..<(ShelfLedger.maximumChecksInFlight + 3)).map { "s\($0)" }
        h.launch(names)
        #expect(Set(h.pending.keys) == Set(names.prefix(ShelfLedger.maximumChecksInFlight).map(path)))
        // Every slot is taken; the queued saved paths are still saved.
        #expect(h.revalidate().isEmpty)
        h.send(.drop([item("x")]))
        #expect(h.saved == (names + ["x"]).map(path))
        // Each answer frees a slot for the next queued path; answering one not yet in flight
        // would record an issue.
        for name in names {
            try h.answer(name, exists: name != "s5")
            #expect(h.ledger.checking.count <= ShelfLedger.maximumChecksInFlight)
        }
        #expect(h.names == names.filter { $0 != "s5" } + ["x"])
        #expect(h.saved == (names.filter { $0 != "s5" } + ["x"]).map(path))
        #expect(!h.ledger.isRestoring)
    }

    @Test func withEverySlotHungDropsAndSavesStillWork() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.send(.drop(dead.map(item)))
        #expect(h.revalidate() == dead)
        for name in dead { try h.timeOut(name) }
        let dropped = h.send(.drop([item("new")]))
        #expect(dropped.contains(.save((dead + ["new"]).map(path))))
        #expect(h.revalidate().isEmpty)
        h.send(.remove(path: path("dead0")))
        #expect(h.saved == (dead.dropFirst() + ["new"]).map(path))
        #expect(h.names == Array(dead.dropFirst()) + ["new"])
    }

    // MARK: Saved order

    /// Review finding: a pending saved path ahead of the user's own drop pushed it out at the cap.
    @Test func aFileDroppedDuringARestoreIsNotPushedOutBySavedPathsStillPending() throws {
        let h = Harness()
        h.launch(["a", "b"])
        h.send(.drop([item("a")]))
        let fresh = (1...49).map { "fresh\($0)" }
        h.send(.drop(fresh.map(item)))
        // "b" is still pending and the oldest, so it is the one the cap drops.
        #expect(h.saved == (["a"] + fresh).map(path))
        // The restore's older "missing" answer about "a" does not undo the drop.
        try h.answer("a", exists: false)
        try h.answer("b", exists: true)
        #expect(h.names == ["a"] + fresh)
        #expect(h.saved == (["a"] + fresh).map(path))
    }

    /// Review finding: the saved list put a pending "b" before the restored "a", so whether "a"
    /// or the newer "b" survived the cap depended on when "b" returned. This is the pending case.
    @Test func aPendingSavedPathKeepsItsSavedPlaceAtTheCap() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        let fresh = (1...49).map { "fresh\($0)" }
        h.send(.drop(fresh.map(item)))
        #expect(h.saved == (["b"] + fresh).map(path))
    }

    /// The same ordering when "b" returns before the relaunch: the same list is saved.
    @Test func aReturnedSavedPathKeepsItsSavedPlaceAtTheCap() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        let fresh = (1...49).map { "fresh\($0)" }
        h.send(.drop(fresh.map(item)))
        try h.answer("b", exists: true)
        #expect(h.names == ["b"] + fresh)
        #expect(h.saved == (["b"] + fresh).map(path))
    }

    /// Review finding: whether a redropped "a" survived the cap depended on whether its restore
    /// result came before the drop. A drop always makes it a session drop, so both timings keep
    /// "a" and evict the older saved "b". This is the result-before-the-drop case.
    @Test func aRedropAfterItsRestoreResultMakesItASessionDrop() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        h.send(.drop([item("a")]))
        try expectSessionDropKept(h)
    }

    /// The same actions with the result for "a" arriving after the drop.
    @Test func aRedropBeforeItsRestoreResultMakesItASessionDrop() throws {
        let h = Harness()
        h.launch(["a", "b"])
        h.send(.drop([item("a")]))
        try h.answer("a", exists: true)
        try expectSessionDropKept(h)
    }

    /// The rule holds after the restore has finished: a restored file dropped again still moves
    /// to the newest end, so the same actions keep "a" and evict "b".
    @Test func aRedropAfterTheRestoreFinishedMakesItASessionDrop() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        try h.answer("b", exists: true)
        #expect(!h.ledger.isRestoring)
        h.send(.drop([item("a")]))
        #expect(h.names == ["b", "a"])
        let fresh = (1...49).map { "fresh\($0)" }
        h.send(.drop(fresh.map(item)))
        #expect(h.names == ["a"] + fresh)
        #expect(h.saved == (["a"] + fresh).map(path))
    }

    /// Drops 49 fresh files after "a" was dropped again, with "b" still pending, then lets "b"
    /// return and relaunches: "a" is kept and "b" evicted at every step.
    private func expectSessionDropKept(_ h: Harness) throws {
        let fresh = (1...49).map { "fresh\($0)" }
        let expected = ["a"] + fresh
        h.send(.drop(fresh.map(item)))
        #expect(h.names == expected)
        #expect(h.saved == expected.map(path))
        try h.answer("b", exists: true)
        #expect(h.names == expected)
        #expect(h.saved == expected.map(path))
        #expect(!h.ledger.isRestoring)

        let relaunched = Harness()
        relaunched.launch(try #require(h.saved).map { ($0 as NSString).lastPathComponent })
        while let name = relaunched.pending.keys.sorted().first {
            try relaunched.answer((name as NSString).lastPathComponent, exists: true)
        }
        #expect(relaunched.names == expected)
        // The saved list already matches, so the relaunch has nothing to write.
        #expect(relaunched.ledger.savedPaths == expected.map(path))
        #expect(relaunched.saved == nil)
    }

    /// Review finding: redropping a restored "a" moved it after the pending "b" in the saved list,
    /// but the visible shelf stayed `[a]`, so no save went out and the new order was lost.
    @Test func aRedropThatOnlyReordersTheSavedListSavesAtOnce() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        let redropped = h.send(.drop([item("a")]))
        // The shelf is unchanged, so nothing is published; the saved list is.
        #expect(redropped == [.save(["b", "a"].map(path))])
        #expect(h.names == ["a"])
    }

    @Test func anEventThatChangesNothingEmitsNothing() throws {
        let h = Harness()
        // A launch whose saved list is already what the ledger would save writes nothing.
        h.launch(["a"])
        #expect(h.saved == nil)
        try h.answer("a", exists: true)
        h.send(.drop([item("x")]))
        let quiet: [ShelfEvent] = [
            .drop([item("x")]),
            .remove(path: path("gone")),
            .checkTimedOut(path: path("gone"), generation: 999),
        ]
        for event in quiet {
            let effects = h.send(event)
            #expect(effects.isEmpty, "\(event)")
        }
        // With every shelved file already in flight, a revalidation does nothing either.
        #expect(h.revalidate() == ["a", "x"])
        let again = h.send(.revalidate)
        #expect(again.isEmpty)
    }

    // MARK: Revalidation queue

    /// Review finding: revalidation admitted the first four shelf files and never reached "e".
    @Test func oneRevalidationChecksAllFiveFilesAsTheFirstFourReturn() throws {
        let h = Harness()
        let names = ["a", "b", "c", "d", "e"]
        h.send(.drop(names.map(item)))
        #expect(h.revalidate() == ["a", "b", "c", "d"])
        let next = try h.answer("a", exists: true)
        #expect(Harness.started(next) == ["e"])
        for name in ["b", "c", "d"] { try h.answer(name, exists: true) }
        try h.answer("e", exists: false)
        #expect(h.names == ["a", "b", "c", "d"])
        // Later rounds reach every file too.
        #expect(h.revalidate() == ["a", "b", "c", "d"])
        #expect(h.ledger.checking.count == ShelfLedger.maximumChecksInFlight)
    }

    @Test func queuedPathsWaitForHungSlotsAndStartAsTheyFree() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.send(.drop(dead.map(item)))
        #expect(h.revalidate() == dead)
        for name in dead { try h.timeOut(name) }
        h.send(.drop([item("x"), item("y")]))
        #expect(h.revalidate().isEmpty)
        // Asking again queues nothing twice.
        #expect(h.revalidate().isEmpty)
        #expect(Harness.started(try h.answer("dead0", exists: true)) == ["x"])
        #expect(Harness.started(try h.answer("dead1", exists: true)) == ["y"])
        #expect(Harness.started(try h.answer("dead2", exists: true)).isEmpty)
        #expect(h.ledger.checking == Set(["dead3", "x", "y"].map(path)))
    }

    @Test func removingOrClearingTakesPathsOutOfTheQueue() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.send(.drop(dead.map(item)))
        #expect(h.revalidate() == dead)
        for name in dead { try h.timeOut(name) }
        h.send(.drop([item("x"), item("y")]))
        #expect(h.revalidate().isEmpty)
        h.send(.remove(path: path("x")))
        #expect(Harness.started(try h.answer("dead0", exists: true)) == ["y"])
        h.send(.drop([item("z")]))
        #expect(h.revalidate().isEmpty)
        h.send(.clear)
        #expect(Harness.started(try h.answer("dead1", exists: true)).isEmpty)
        #expect(h.ledger.checking == Set(["dead2", "dead3", "y"].map(path)))
    }

    // MARK: Contents

    @Test func dropsDedupeAndKeepTheNewest() {
        let h = Harness()
        let names = (0..<(ShelfContent.maximumItems + 5)).map { "f\($0)" }
        h.send(.drop(names.map(item)))
        h.send(.drop([item("f10")]))
        #expect(h.ledger.shelf.items.count == ShelfContent.maximumItems)
        #expect(h.names.first == "f5")
        #expect(h.names.last == names.last)
    }

    @Test func anEmptyShelfEndsTheActivity() {
        let h = Harness()
        let dropped = h.send(.drop([item("a")]))
        #expect(dropped == [.save([path("a")]), .publish(ShelfContent(items: [item("a")]))])
        let removed = h.send(.remove(path: path("a")))
        #expect(removed == [.save([]), .end])
    }
}
