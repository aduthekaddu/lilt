import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func item(_ name: String) -> ShelfItem {
    ShelfItem(path: "/tmp/\(name)", name: name, isDirectory: false)
}

private func path(_ name: String) -> String { "/tmp/\(name)" }

private func record(_ name: String, bookmark: Data? = nil) -> ShelfRecord {
    ShelfRecord(path: path(name), bookmark: bookmark)
}

/// Stands for the bookmark a check made of the file now called `name`.
private func bookmark(_ name: String) -> Data { Data(name.utf8) }

private struct Missing: Error {}

/// Drives a ledger and records what it asked for, the way `ShelfSource` does. Checks are kept
/// by path until the test answers them.
private final class Harness {
    var ledger = ShelfLedger()
    var now = t0
    var effects: [ShelfEffect] = []
    /// Generations of the checks the ledger asked for and the test has not answered.
    var pending: [String: Int] = [:]
    /// The bookmark each check in flight was given.
    var bookmarks: [String: Data] = [:]

    @discardableResult
    func send(_ event: ShelfEvent) -> [ShelfEffect] {
        let produced = ledger.reduce(event, now: now)
        effects += produced
        for case .check(let path, let bookmark, let generation) in produced {
            if pending[path] != nil { Issue.record("a second check of \(path) while one is in flight") }
            pending[path] = generation
            bookmarks[path] = bookmark
        }
        return produced
    }

    /// The last files saved, or nil if nothing was saved.
    var savedRecords: [ShelfRecord]? {
        effects.reversed().lazy.compactMap { if case .save(let records) = $0 { records } else { nil } }.first
    }

    var saved: [String]? { savedRecords?.map(\.path) }

    var names: [String] { ledger.shelf.items.map(\.name) }
    /// The names of the files on the shelf that can be dragged out.
    var available: [String] { ledger.shelf.items.filter(\.isAvailable).map(\.name) }

    /// Asks for a revalidation and returns the names of the files it started checking.
    func revalidate() -> [String] {
        Self.started(send(.revalidate))
    }

    /// The names of the files whose checks `effects` started.
    static func started(_ effects: [ShelfEffect]) -> [String] {
        effects.compactMap {
            if case .check(let path, _, _) = $0 { (path as NSString).lastPathComponent } else { nil }
        }
    }

    /// Answers the check in flight for `name`: the file exists or it does not.
    @discardableResult
    func answer(_ name: String, exists: Bool) throws -> [ShelfEffect] {
        try answer(name, found: exists ? ShelfFinding(item: item(name), bookmark: nil) : nil)
    }

    /// Answers the check in flight for `name`: the file is now called `newName`.
    @discardableResult
    func answer(_ name: String, nowCalled newName: String) throws -> [ShelfEffect] {
        try answer(name, found: ShelfFinding(item: item(newName), bookmark: bookmark(newName)))
    }

    @discardableResult
    func answer(_ name: String, found: ShelfFinding?) throws -> [ShelfEffect] {
        guard let generation = pending.removeValue(forKey: path(name)) else {
            Issue.record("no check of \(name) in flight")
            throw Missing()
        }
        return send(.checkReturned(path: path(name), generation: generation, found: found))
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

    /// Lets the time to take back the last removal, or an earlier one, run out.
    func letUndoExpire(_ offer: Int = 0) {
        let offers = effects.compactMap { if case .expireUndo(let number, _) = $0 { number } else { nil } }
        send(.undoExpired(number: offers[offers.count - 1 - offer]))
    }

    func launch(_ names: [String]) {
        send(.launch(saved: names.map { record($0) }))
    }
}

@Suite("Shelf pages")
struct ShelfPageTests {
    /// Room for five tiles, and for four with an arrow on both sides.
    private static let row = ShelfRow(width: 5 * 64 + 4 * 8, tile: 64, gap: 8)

    private func page(turned: Int = 0, files: Int, dropping: Bool = false, row: ShelfRow = row) -> ShelfPage {
        ShelfPage(turned: turned, files: files, dropping: dropping, row: row)
    }

    private func line(files: Int, turned: Int, removed: Int = 0) -> String {
        let shelf = ShelfContent(items: (0..<files).map { item("f\($0)") }, removed: removed)
        return shelf.summary(page(turned: turned, files: files))
    }

    @Test func pagesCountFromTheNewestFiles() {
        let pages = (0...2).map { page(turned: $0, files: 9) }
        #expect(pages.map(\.items) == [5..<9, 1..<5, 0..<1])
        #expect(pages.map(\.number) == [1, 2, 3])
        #expect(pages.map(\.count) == [3, 3, 3])
    }

    @Test func filesThatFitTheRowAreOnePage() {
        #expect((1...5).allSatisfy { page(files: $0).items == 0..<$0 && page(files: $0).count == 1 })
        #expect(page(files: 6).items == 2..<6)
        let narrower = ShelfRow(width: Self.row.width - 1, tile: 64, gap: 8)
        #expect(page(files: 5, row: narrower).items == 1..<5)
        let wide = ShelfRow(width: 7 * 64 + 6 * 8, tile: 64, gap: 8)
        #expect(page(files: 7, row: wide).count == 1)
        #expect(page(files: 8, row: wide).items == 4..<8)
    }

    /// The target is one of the tiles, and the files make room for it.
    @Test func whileDroppingTheTargetTakesATile() {
        #expect(page(files: 0, dropping: true).items.isEmpty)
        #expect(page(files: 4, dropping: true).items == 0..<4)
        #expect(page(files: 5, dropping: true).items == 2..<5)
    }

    /// Files leave while an older page is showing.
    @Test func aPageThatIsGoneIsTheOldestThereIs() {
        #expect(page(turned: 2, files: 6) == page(turned: 1, files: 6))
        #expect(page(turned: 2, files: 5).items == 0..<5)
        let empty = page(turned: 2, files: 0)
        #expect(empty.items.isEmpty && empty.number == 1 && empty.count == 1)
    }

    @Test func theLineAboveTheFilesSaysHowManyAndWhere() {
        #expect(line(files: 1, turned: 0) == "1 file · drag out to use")
        #expect(line(files: 5, turned: 0) == "5 files · drag out to use")
        #expect(line(files: 6, turned: 0) == "6 files · 1 of 2")
        #expect(line(files: 6, turned: 1) == "6 files · 2 of 2")
    }

    @Test func aRemovalSaysThatNothingWasDeleted() {
        #expect(line(files: 4, turned: 0, removed: 1) == "1 file removed, original kept")
        #expect(line(files: 0, turned: 0, removed: 5) == "5 files removed, originals kept")
    }
}

@Suite("Shelf ledger")
struct ShelfLedgerTests {
    @Test func oneDeleteOffersOneUndoForTheWholeGroup() {
        let h = Harness()
        h.send(.drop(["a", "b", "c"].map(item)))
        let effects = h.send(.remove(paths: [path("c"), path("a")]))
        #expect(h.names == ["b"])
        #expect(h.ledger.shelf.removed == 2)
        #expect(effects.filter { if case .expireUndo = $0 { true } else { false } }.count == 1)
        h.send(.undo())
        #expect(h.names == ["a", "b", "c"])
    }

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

    /// A file already dropped when the restore starts is a session drop, even if it was saved too.
    @Test func aRestoreGoesUnderFilesDroppedBeforeIt() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("new")]))
        h.launch(["a", "b", "c"])
        #expect(h.saved == ["b", "c", "a", "new"].map(path))
        try h.answer("c", exists: true)
        try h.answer("b", exists: true)
        #expect(h.names == ["b", "c", "a", "new"])
        #expect(h.saved == ["b", "c", "a", "new"].map(path))
    }

    @Test func aRestoreKeepsSavedFilesThatAreGone() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: false)
        try h.answer("b", exists: true)
        #expect(h.names == ["a", "b"])
        #expect(h.available == ["b"])
        #expect(h.ledger.savedRecords == [record("a"), record("b")])
        #expect(!h.ledger.isRestoring)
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
        h.send(.remove(paths: [path("a")]))
        #expect(h.saved == [path("b")])
        try h.answer("a", exists: true)
        try h.answer("b", exists: true)
        #expect(h.names == ["b"])
    }

    @Test func aFileThatGoesMissingDuringARestoreKeepsItsPlace() throws {
        let h = Harness()
        h.launch(["a", "b"])
        try h.answer("a", exists: true)
        // "b" is still being restored; "a" is checked again and has gone.
        #expect(h.revalidate() == ["a"])
        try h.answer("a", exists: false)
        #expect(h.names == ["a"])
        #expect(h.available.isEmpty)
        try h.answer("b", exists: true)
        #expect(h.names == ["a", "b"])
        #expect(h.available == ["b"])
    }

    @Test func aFileDroppedAgainDuringARestoreIsKept() throws {
        let h = Harness()
        h.launch(["a"])
        h.send(.drop([item("a")]))
        h.send(.remove(paths: [path("a")]))
        h.send(.drop([item("a")]))
        // The restore's check started before the drop that confirmed "a".
        try h.answer("a", exists: false)
        #expect(h.available == ["a"])
        #expect(h.saved == [path("a")])
    }

    /// Review finding 3: a hung restore must not swallow edits, nor drop saved files it has not
    /// been able to check. A file whose check hangs takes its place, not available until then.
    @Test func editsDuringAHungRestoreAreSavedWithTheUnconfirmedSavedPaths() throws {
        let h = Harness()
        h.launch(["a", "dead", "b"])
        try h.answer("a", exists: true)
        try h.answer("b", exists: true)
        #expect(h.names == ["a", "b"])
        try h.timeOut("dead")
        #expect(!h.ledger.isRestoring)
        #expect(h.names == ["a", "dead", "b"])
        #expect(h.available == ["a", "b"])
        h.send(.drop([item("c")]))
        #expect(h.saved == ["a", "dead", "b", "c"].map(path))
        h.send(.remove(paths: [path("b")]))
        #expect(h.saved == ["a", "dead", "c"].map(path))
        #expect(h.names == ["a", "dead", "c"])
        try h.answer("dead", exists: true)
        #expect(h.available == ["a", "dead", "c"])
    }

    /// Review finding 2: a check that saw "a" missing, then stalled on another path, took "a" away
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
        #expect(h.available == ["a", "x"])
        // The stalled neighbour returns at last, missing.
        try h.answer("dead", exists: false)
        #expect(h.available == ["a", "x"])
        #expect(h.names == ["a", "dead", "x"])
        #expect(h.saved == ["a", "dead", "x"].map(path))
    }

    // MARK: Checks

    @Test func aMissingFileStaysMarkedUntilItIsFoundAgain() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b")]))
        #expect(h.revalidate() == ["a", "b"])
        let gone = ShelfItem(path: path("a"), name: "a", isDirectory: false, isAvailable: false)
        // What is saved does not change: the file is still on the shelf.
        #expect(try h.answer("a", exists: false) == [.publish(ShelfContent(items: [gone, item("b")]))])
        try h.answer("b", exists: true)
        // Still missing: nothing to say again.
        #expect(h.revalidate() == ["a", "b"])
        #expect(try h.answer("a", exists: false).isEmpty)
        try h.answer("b", exists: true)
        #expect(h.revalidate() == ["a", "b"])
        #expect(try h.answer("a", exists: true) == [.publish(ShelfContent(items: [item("a"), item("b")]))])
    }

    @Test func aMissingFileCanBeRemovedOrDroppedAgain() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b")]))
        _ = h.revalidate()
        try h.answer("a", exists: false)
        try h.answer("b", exists: false)
        #expect(h.available.isEmpty)
        h.send(.remove(paths: [path("b")]))
        #expect(h.names == ["a"])
        // The drag source vouches for the file, so it is there again without waiting for a check.
        h.send(.drop([item("a")]))
        #expect(h.available == ["a"])
    }

    // MARK: Following

    @Test func aRenamedFileKeepsItsPlaceUnderItsNewName() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b"), item("c")]))
        _ = h.revalidate()
        let effects = try h.answer("b", nowCalled: "b2")
        #expect(effects == [.save([record("a"), record("b2", bookmark: bookmark("b2")), record("c")]),
                            .publish(ShelfContent(items: [item("a"), item("b2"), item("c")]))])
        try h.answer("a", exists: true)
        try h.answer("c", exists: true)
        // The next check looks at the new path, with the bookmark the last one made.
        #expect(h.revalidate() == ["a", "b2", "c"])
        #expect(h.bookmarks[path("b2")] == bookmark("b2"))
        // The old path is free: another file dropped from there is a new entry.
        h.send(.drop([item("b")]))
        #expect(h.names == ["a", "b2", "c", "b"])
    }

    @Test func aMissingFileThatTurnsUpElsewhereIsFollowed() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b")]))
        _ = h.revalidate()
        try h.answer("a", exists: false)
        try h.answer("b", exists: true)
        _ = h.revalidate()
        try h.answer("a", nowCalled: "a2")
        #expect(h.available == ["a2", "b"])
    }

    @Test func aFileRenamedOverAnotherShelvedOneBecomesThatEntry() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b"), item("c")]))
        _ = h.revalidate()
        try h.answer("a", exists: true)
        try h.answer("b", exists: false)
        try h.answer("c", nowCalled: "b")
        #expect(h.names == ["a", "b"])
        #expect(h.available == ["a", "b"])
        #expect(h.savedRecords == [record("a"), record("b", bookmark: bookmark("b"))])
    }

    @Test func aFileRenamedOntoAPathARestoreIsStillWaitingForBecomesThatEntry() throws {
        let h = Harness()
        h.launch(["a", "b", "c"])
        try h.answer("c", nowCalled: "a")
        #expect(h.names == ["a"])
        #expect(h.saved == ["a", "b"].map(path))
        // The check of "a" that started earlier saw it missing; the finding is newer.
        try h.answer("a", exists: false)
        try h.answer("b", exists: true)
        #expect(h.available == ["a", "b"])
    }

    @Test func aFileRenamedWhileLiltWasNotRunningKeepsItsSavedPlace() throws {
        let h = Harness()
        h.send(.launch(saved: [record("a", bookmark: bookmark("a")), record("b"), record("c")]))
        #expect(h.bookmarks[path("a")] == bookmark("a"))
        #expect(h.savedRecords == nil)
        try h.answer("c", exists: true)
        try h.answer("a", nowCalled: "a2")
        h.send(.drop([item("x")]))
        try h.answer("b", nowCalled: "b2")
        #expect(h.names == ["a2", "b2", "c", "x"])
        // A restored file dropped again under its new name is still a restored file.
        h.send(.drop([item("a2")]))
        #expect(h.names == ["b2", "c", "x", "a2"])
    }

    @Test func aFileDroppedAgainDuringACheckIsNotFollowedAway() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        _ = h.revalidate()
        // The check found the first "a" under another name; the user then dropped a new "a".
        h.send(.drop([item("a")]))
        try h.answer("a", nowCalled: "old")
        #expect(h.names == ["a"])
    }

    @Test func aFileRemovedDuringACheckIsNotBroughtBackUnderItsNewName() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("b")]))
        _ = h.revalidate()
        h.send(.remove(paths: [path("a")]))
        try h.answer("a", nowCalled: "a2")
        #expect(h.names == ["b"])
        #expect(h.saved == [path("b")])
    }

    // MARK: Checks in flight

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

    @Test func aFileDroppedAgainDuringACheckIsNotMarkedMissingByItsResult() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        #expect(h.revalidate() == ["a"])
        // Nothing on the shelf changes, but the drop confirms "a" after the check started.
        #expect(h.send(.drop([item("a")])).isEmpty)
        try h.answer("a", exists: false)
        #expect(h.available == ["a"])
    }

    @Test func aFileRemovedAndDroppedAgainDuringACheckIsNotMarkedMissingByItsResult() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        #expect(h.revalidate() == ["a"])
        h.send(.remove(paths: [path("a")]))
        h.send(.drop([item("a")]))
        try h.answer("a", exists: false)
        #expect(h.available == ["a"])
    }

    // MARK: Hung paths

    /// Review finding 4: a hung file must not stop a healthy one beside it from being checked.
    @Test func aHealthyFileCheckedNextToAHungOneIsStillMarkedWhenItGoesMissing() throws {
        let h = Harness()
        h.send(.drop([item("a"), item("dead")]))
        #expect(h.revalidate() == ["a", "dead"])
        try h.timeOut("dead")
        try h.answer("a", exists: true)
        #expect(h.ledger.unreachable == [path("dead")])
        // "a" is checked again and has gone; "dead" is still in flight and not asked again.
        #expect(h.revalidate() == ["a"])
        try h.answer("a", exists: false)
        #expect(h.names == ["a", "dead"])
        #expect(h.available == ["dead"])
    }

    /// Review finding 1: removing a hung path does not end its check.
    @Test func aRemovedAndRedroppedHungPathStartsNoSecondCheck() throws {
        let h = Harness()
        h.send(.drop([item("dead")]))
        #expect(h.revalidate() == ["dead"])
        try h.timeOut("dead")
        h.send(.remove(paths: [path("dead")]))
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

    @Test func anUnreachablePathIsNotCheckedAgainUntilItsCheckReturns() throws {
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
        #expect(h.available.isEmpty)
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

    @Test func restartingTheShelfWaitsForTheSameChecks() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.launch(dead)
        let first = h.pending
        for _ in 0..<3 {
            h.ledger.stop()
            h.launch(dead + ["note"])
            #expect(h.pending == first)
        }
        try h.timeOut("dead0")
        h.ledger.stop()
        h.launch(dead + ["note"])
        #expect(h.names.contains("dead0"))
        #expect(Harness.started(try h.answer("dead0", exists: false)) == ["note"])
        h.ledger.stop()
        #expect(try h.answer("note", exists: true).isEmpty)
        h.launch(["next"])
        #expect(h.pending[path("next")] != nil)
    }

    @Test func aPasteKeepsItsPlaceWhileWaitingAndWhenUnreachable() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.launch(dead + ["note"])
        let fresh = (0..<ShelfContent.maximumItems).map { "fresh\($0)" }
        let expected = ["note"] + fresh.dropFirst()
        h.send(.drop(fresh.map(item), keeping: [path("note")]))
        #expect(h.saved == expected.map(path))
        #expect(h.names == Array(fresh.dropFirst()))
        try h.answer("dead0", exists: false)
        try h.timeOut("note")
        h.send(.drop([item("more")], keeping: [path("note")]))
        #expect(h.names == ["note"] + fresh.dropFirst(2) + ["more"])
        #expect(h.saved == h.names.map(path))
        try h.answer("note", exists: true)
        #expect(h.available.first == "note")
    }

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
        #expect(h.names == names + ["x"])
        #expect(h.available == names.filter { $0 != "s5" } + ["x"])
        #expect(h.saved == (names + ["x"]).map(path))
        #expect(!h.ledger.isRestoring)
    }

    @Test func withEverySlotHungDropsAndSavesStillWork() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.send(.drop(dead.map(item)))
        #expect(h.revalidate() == dead)
        for name in dead { try h.timeOut(name) }
        let dropped = h.send(.drop([item("new")]))
        #expect(dropped.contains(.save((dead + ["new"]).map { record($0) })))
        #expect(h.revalidate().isEmpty)
        h.send(.remove(paths: [path("dead0")]))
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
        #expect(h.available == ["a"] + fresh)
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
        #expect(relaunched.ledger.savedRecords.map(\.path) == expected.map(path))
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
        #expect(redropped == [.save([record("b"), record("a")])])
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
            .remove(paths: [path("gone")]),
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
        #expect(h.available == ["a", "b", "c", "d"])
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
        h.send(.remove(paths: [path("x")]))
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
        #expect(h.names == names.dropFirst(5).filter { $0 != "f10" } + ["f10"])
    }

    /// The shelf opens on its newest files, so a file dropped again is not left where nobody looks.
    @Test func aFileDroppedAgainMovesToTheNewestPlace() throws {
        let h = Harness()
        h.send(.drop(["a", "b", "c", "d"].map(item)))
        _ = h.revalidate()
        try h.answer("b", nowCalled: "b")
        h.send(.drop([item("b"), item("x"), item("a")]))
        #expect(h.names == ["c", "d", "b", "x", "a"])
        // What was known about it goes with it.
        #expect(h.savedRecords == [record("c"), record("d"), record("b", bookmark: bookmark("b")), record("x"), record("a")])
    }

    @Test func droppingTheOldestFileAgainOnAFullShelfKeepsIt() {
        let h = Harness()
        h.send(.drop((0..<ShelfContent.maximumItems).map { item("f\($0)") }))
        h.send(.drop([item("f0"), item("new")]))
        #expect(h.ledger.shelf.items.count == ShelfContent.maximumItems)
        #expect(h.names.prefix(2) == ["f2", "f3"])
        #expect(h.names.suffix(2) == ["f0", "new"])
        #expect(h.ledger.savedRecords.map(\.path) == h.ledger.shelf.items.map(\.path))
    }

    @Test func anEmptyShelfEndsTheActivityOnceItCannotBeUndone() {
        let h = Harness()
        let dropped = h.send(.drop([item("a")]))
        #expect(dropped == [.save([record("a")]), .publish(ShelfContent(items: [item("a")]))])
        let removed = h.send(.remove(paths: [path("a")]))
        #expect(removed == [.save([]), .publish(ShelfContent(items: [], removed: 1)), .expireUndo(number: 1, after: 6)])
        #expect(h.send(.undoExpired(number: 1)) == [.end])
        #expect(h.send(.undo()).isEmpty)
    }

    // MARK: Undo

    @Test func undoAfterClearPutsEveryFileBackAsItWas() throws {
        let h = Harness()
        h.send(.drop(["a", "b", "c"].map(item)))
        _ = h.revalidate()
        try h.answer("a", nowCalled: "a2")
        try h.answer("b", exists: false)
        try h.answer("c", nowCalled: "c")
        let before = (h.ledger.shelf, h.savedRecords)
        h.send(.clear)
        #expect(h.names.isEmpty)
        #expect(h.savedRecords == [])
        #expect(h.ledger.shelf.removed == 3)
        h.send(.undo())
        #expect(h.ledger.shelf == before.0)
        #expect(h.savedRecords == before.1)
        // It can be taken back once.
        #expect(h.send(.undo()).isEmpty)
    }

    @Test(arguments: ["a", "b", "c"])
    func undoAfterRemovingOneFilePutsItBackInItsPlace(name: String) {
        let h = Harness()
        h.send(.drop(["a", "b", "c"].map(item)))
        h.send(.remove(paths: [path(name)]))
        h.send(.drop([item("x")]))
        #expect(h.ledger.shelf.removed == 1)
        h.send(.undo())
        #expect(h.names == ["a", "b", "c", "x"])
    }

    @Test func filesRemovedOneAfterAnotherComeBackTogether() {
        let h = Harness()
        h.send(.drop(["a", "b", "c"].map(item)))
        h.send(.remove(paths: [path("b")]))
        h.send(.remove(paths: [path("a")]))
        #expect(h.ledger.shelf.removed == 2)
        // The first removal's time running out does not cut the second one's short.
        h.letUndoExpire(1)
        #expect(h.ledger.shelf.removed == 2)
        h.send(.undo())
        #expect(h.names == ["a", "b", "c"])
    }

    /// Files still waiting for their checks count too, and a pasted one is nowhere else.
    @Test func undoOnAFullShelfKeepsPastedFilesAndTheOnesStillWaiting() throws {
        let h = Harness()
        let dead = (0..<ShelfLedger.maximumChecksInFlight).map { "dead\($0)" }
        h.launch(["note"] + dead + ["slow"])
        try h.answer("note", exists: true)
        h.send(.drop([item("gone")]))
        h.send(.remove(paths: [path("gone")]))
        let fresh = (0..<ShelfContent.maximumItems - 2).map { "fresh\($0)" }
        h.send(.drop(fresh.map(item), keeping: [path("note")]))
        #expect(h.saved == (["note", "slow"] + fresh).map(path))
        h.send(.undo(keeping: [path("note")]))
        #expect(h.saved == (["note", "gone"] + fresh).map(path))
        #expect(h.names == ["note", "gone"] + fresh)
    }

    @Test func afterItsTimeARemovalStands() {
        let h = Harness()
        h.send(.drop(["a", "b"].map(item)))
        h.send(.remove(paths: [path("a")]))
        h.letUndoExpire()
        #expect(h.ledger.shelf == ShelfContent(items: [item("b")]))
        h.send(.undo())
        #expect(h.names == ["b"])
        // The next removal is on its own.
        h.send(.remove(paths: [path("b")]))
        #expect(h.ledger.shelf.removed == 1)
    }

    /// The user has already taken care of "a": it is the newest file, not the one that was removed.
    @Test func aFileDroppedAgainAfterItsRemovalKeepsItsNewPlace() {
        let h = Harness()
        h.send(.drop(["a", "b", "c"].map(item)))
        h.send(.clear)
        h.send(.drop([item("a")]))
        #expect(h.ledger.shelf.removed == 2)
        h.send(.undo())
        #expect(h.names == ["b", "c", "a"])

        h.send(.remove(paths: [path("c")]))
        h.send(.drop([item("c")]))
        #expect(h.ledger.shelf.removed == 0)
        h.send(.undo())
        #expect(h.names == ["b", "a", "c"])
    }

    @Test func undoOnAFullShelfKeepsTheNewestFiles() {
        let h = Harness()
        h.send(.drop(["a", "b"].map(item)))
        h.send(.clear)
        let fresh = (1..<ShelfContent.maximumItems).map { "fresh\($0)" }
        h.send(.drop(fresh.map(item)))
        h.send(.undo())
        #expect(h.names == ["b"] + fresh)
    }

    /// Files the restore was still looking for are cleared with the rest, so they come back with it.
    @Test func undoAfterAClearDuringARestoreBringsBackTheSavedFiles() throws {
        let h = Harness()
        h.launch(["a", "b", "c"])
        try h.answer("b", exists: true)
        h.send(.clear)
        #expect(h.saved == [])
        h.send(.undo())
        #expect(h.names == ["a", "b", "c"])
        #expect(h.saved == ["a", "b", "c"].map(path))
        // Their checks are still in flight, and count.
        try h.answer("a", exists: true)
        try h.answer("c", exists: false)
        #expect(h.available == ["a", "b"])
    }

    /// A check that started before "a" was dropped last cannot say that it is gone.
    @Test func aRemovalAndItsUndoDoNotMakeAnOldCheckCount() throws {
        let h = Harness()
        h.send(.drop([item("a")]))
        _ = h.revalidate()
        h.send(.drop([item("a")]))
        h.send(.remove(paths: [path("a")]))
        h.send(.undo())
        try h.answer("a", exists: false)
        #expect(h.available == ["a"])
    }

    @Test func aRemovalThatTakesNothingLeavesTheLastOneOffered() {
        let h = Harness()
        h.send(.drop([item("a")]))
        h.send(.clear)
        #expect(h.send(.clear).isEmpty)
        #expect(h.send(.remove(paths: [path("a")])).isEmpty)
        h.send(.undo())
        #expect(h.names == ["a"])
    }

    // MARK: Saved files

    @Test func theSavedPathsDecideTheShelfAndTheRecordsAddWhatIsKnown() {
        let a = record("a", bookmark: bookmark("a"))
        let b = ShelfRecord(path: path("b"), isDirectory: true, bookmark: bookmark("b"))
        #expect(ShelfRecord.saved(paths: ["a", "b"].map(path), records: [a, b]) == [a, b])
        // Lilt 1.0.0 saved only paths.
        #expect(ShelfRecord.saved(paths: ["a", "b"].map(path), records: []) == [record("a"), record("b")])
        // Lilt 1.0.0 ran in between: it removed "a", added "c" and left the records alone.
        #expect(ShelfRecord.saved(paths: ["b", "c"].map(path), records: [a, b]) == [b, record("c")])
        // Not a file's path.
        #expect(ShelfRecord.saved(paths: ["", "a"], records: []).isEmpty)
    }
}
