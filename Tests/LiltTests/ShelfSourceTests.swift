import Foundation
import Testing
@testable import Lilt
import LiltCore

/// The shelf with its real source, real files in a temporary folder and defaults of its own.
@MainActor
@Suite("Shelf files on disk")
struct ShelfSourceTests {
    @Test func launchKeepsRestoringCapturesAndDiscardsOnlyOrphans() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["Clipboard/Note-120000.txt", "original.txt"])
        rig.shelf.stop()
        try rig.write("Clipboard/orphan.txt")
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: rig.path("Clipboard/Note-120000.txt"))
        rig.relaunch()
        await rig.expect(["Note-120000.txt", "original.txt"])
        #expect(!FileManager.default.fileExists(atPath: rig.path("Clipboard/orphan.txt")))
    }

    @Test func restoreFollowsARenamedCaptureBeforeCleaningTheDirectory() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["Clipboard/before.txt"])
        rig.shelf.stop()
        try rig.move("Clipboard/before.txt", to: "Clipboard/after.txt")
        rig.relaunch()
        await rig.expect(["after.txt"])
        #expect(FileManager.default.fileExists(atPath: rig.path("Clipboard/after.txt")))
    }

    @Test func onlyCapturesLeaveDiskAfterUndoExpires() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["Clipboard/note.txt", "original.txt"])
        rig.shelf.clear()
        #expect(FileManager.default.fileExists(atPath: rig.path("Clipboard/note.txt")))
        rig.shelf.undo()
        await rig.expect(["note.txt", "original.txt"])
        rig.shelf.clear()
        try await Task.sleep(for: .seconds(UndoOffer<[ShelfItem]>().duration + 0.25))
        #expect(rig.shelf.shelf.removed == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.path("Clipboard/note.txt")))
        #expect(FileManager.default.fileExists(atPath: rig.path("original.txt")))
    }

    /// Lilt has the only copy of what was pasted, so it is not deleted to make room for something else.
    @Test func whatWasPastedStaysOnAFullShelf() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        let others = (2..<ShelfContent.maximumItems).map { "\($0).txt" }
        try await rig.shelve(["Clipboard/One.png", "Clipboard/Two.png"] + others)
        for name in ["Clipboard/One.jpg", "dropped.txt"] {
            try rig.write(name)
            #expect(rig.shelf.add([rig.file(name)]) == [rig.file(name)])
        }
        #expect(rig.items.map(\.name) == ["One.png", "Two.png"] + others.dropFirst(2) + ["One.jpg", "dropped.txt"])
        for name in ["One.png", "Two.png"] { #expect(FileManager.default.fileExists(atPath: rig.path("Clipboard/\(name)"))) }
    }

    @Test func aFullDropDuringTwoRestartsKeepsThePastedFile() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        let first = (0..<ShelfLedger.maximumChecksInFlight).map { "first\($0)" }
        let note = "Clipboard/note.txt"
        let fresh = (0..<ShelfContent.maximumItems).map { "fresh\($0)" }
        for name in first + [note] + fresh { try rig.write(name) }
        rig.shelf.add((first + [note]).map(rig.file))
        // No check can report back to the main actor until the first await.
        rig.restart()
        #expect(rig.shelf.add(fresh.map(rig.file)) == Array(fresh.dropFirst()).map(rig.file))
        #expect(rig.defaults.stringArray(forKey: "shelfPaths")?.first == rig.path(note))
        rig.restart()
        await rig.expect(["note.txt"] + fresh.dropFirst())
        #expect(FileManager.default.fileExists(atPath: rig.path(note)))
    }

    @Test func aShelfFullOfWhatWasPastedTakesNothingMore() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        let pasted = (1...ShelfContent.maximumItems).map { "Clipboard/\($0).txt" }
        try await rig.shelve(pasted)
        try rig.write("dropped.txt")
        #expect(rig.shelf.add([rig.file("dropped.txt")]).isEmpty)
        #expect(rig.items.map(\.path) == pasted.map(rig.path))
    }

    /// The tray shows the files it is told were kept.
    @Test func aShelfWithRoomForOneFileSaysWhichOfTwoItKept() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve((1..<ShelfContent.maximumItems).map { "Clipboard/\($0).txt" })
        for name in ["first.txt", "second.txt"] { try rig.write(name) }
        #expect(rig.shelf.add([rig.file("first.txt"), rig.file("second.txt")]) == [rig.file("second.txt")])
        #expect(rig.items.last?.name == "second.txt")
        #expect(!rig.items.contains { $0.name == "first.txt" })
    }

    @Test func aRenamedFileStaysOnTheShelfUnderItsNewName() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["first.txt", "alpha.txt", "last.txt"])
        try rig.move("alpha.txt", to: "alpha-renamed.txt")
        await rig.expect(["first.txt", "alpha-renamed.txt", "last.txt"])
        #expect(rig.items[1].path == rig.path("alpha-renamed.txt"))
        // And again, from its new name.
        try rig.move("alpha-renamed.txt", to: "alpha.txt")
        await rig.expect(["first.txt", "alpha.txt", "last.txt"])
    }

    @Test func aRenameThatOnlyChangesCaseIsFollowed() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["readme.md"])
        try rig.move("readme.md", to: "README.md")
        await rig.expect(["README.md"])
    }

    @Test func aMovedFileIsFollowedAndSoIsAFileInARenamedFolder() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["alpha.txt", "Photos/shot.png", "Old/"])
        try rig.makeFolder("Archive")
        try rig.move("alpha.txt", to: "Archive/alpha.txt")
        try rig.move("Photos", to: "Pictures")
        try rig.move("Old", to: "New")
        await rig.expect(["alpha.txt", "shot.png", "New"])
        #expect(rig.items.map(\.path) == ["Archive/alpha.txt", "Pictures/shot.png", "New"].map(rig.path))
        #expect(rig.items.map(\.isDirectory) == [false, false, true])
    }

    /// Many apps save by putting a new file in the old one's place.
    @Test func aFileReplacedByASaveIsFollowedWhenItIsRenamedLater() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["draft.txt"])
        let before = rig.bookmarks
        try Data("saved".utf8).write(to: rig.file("draft.txt"), options: .atomic)
        await rig.expect(["draft.txt"], until: { rig.bookmarks != before })
        try rig.move("draft.txt", to: "final.txt")
        await rig.expect(["final.txt"])
    }

    /// The shelved file moves away and another takes its path, which is now the shelved one.
    @Test func aNewFileAtTheShelvedPathIsTheOneFollowedFromThen() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["report.txt"])
        let before = rig.bookmarks
        try rig.move("report.txt", to: "old report.txt")
        try rig.write("report.txt")
        await rig.expect(["report.txt"], until: { rig.bookmarks != before })
        try rig.move("report.txt", to: "new report.txt")
        await rig.expect(["new report.txt"])
    }

    @Test func aDeletedFileStaysUntilItReturnsOrIsRemoved() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["first.txt", "alpha.txt"])
        try rig.delete("alpha.txt")
        await rig.expect(["first.txt", "alpha.txt"], notFound: ["alpha.txt"])
        #expect(ShelfDrag.provider(for: rig.items[1]).registeredTypeIdentifiers.isEmpty)
        try rig.write("alpha.txt")
        await rig.expect(["first.txt", "alpha.txt"])
        try rig.delete("alpha.txt")
        await rig.expect(["first.txt", "alpha.txt"], notFound: ["alpha.txt"])
        rig.shelf.remove([rig.path("alpha.txt")])
        await rig.expect(["first.txt"])
    }

    @Test func aFileInTheTrashIsNotFoundUntilItIsPutBack() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["alpha.txt"])
        // A folder with the Trash's name: the real one is the user's.
        try rig.makeFolder(".Trash")
        try rig.move("alpha.txt", to: ".Trash/alpha.txt")
        await rig.expect(["alpha.txt"], notFound: ["alpha.txt"])
        #expect(rig.items.map(\.path) == [rig.path("alpha.txt")])
        // Put back somewhere else.
        try rig.move(".Trash/alpha.txt", to: "restored.txt")
        await rig.expect(["restored.txt"])
    }

    @Test func aFileRenamedOverAnotherShelvedFileLeavesOneEntry() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["a.txt", "b.txt", "c.txt"])
        try rig.delete("a.txt")
        try rig.move("c.txt", to: "a.txt")
        await rig.expect(["a.txt", "b.txt"])
    }

    @Test func aFileRenamedWhileLiltWasNotRunningIsFollowedAtLaunch() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        try await rig.shelve(["alpha.txt", "beta.txt", "Folder/"])
        rig.shelf.stop()
        try rig.move("alpha.txt", to: "alpha-renamed.txt")
        try rig.delete("beta.txt")
        try rig.delete("Folder")
        rig.relaunch()
        await rig.expect(["alpha-renamed.txt", "beta.txt", "Folder"], notFound: ["beta.txt", "Folder"])
        #expect(rig.items[2].isDirectory)
    }

    @Test func aShelfSavedByLilt100LoadsAndCanGoBack() async throws {
        let rig = try ShelfRig()
        defer { rig.close() }
        rig.shelf.stop()
        try rig.write("alpha.txt")
        try rig.write("beta.txt")
        // What 1.0.0 left behind: an array of paths and nothing else.
        rig.defaults.set(["alpha.txt", "gone.txt", "beta.txt"].map(rig.path), forKey: "shelfPaths")
        rig.relaunch()
        await rig.expect(["alpha.txt", "gone.txt", "beta.txt"], notFound: ["gone.txt"], until: { rig.bookmarks.compactMap { $0 }.count == 2 })
        // 1.0.0 reads the same key back, with the names the files have now.
        try rig.move("alpha.txt", to: "alpha-renamed.txt")
        await rig.expect(["alpha-renamed.txt", "gone.txt", "beta.txt"], notFound: ["gone.txt"])
        #expect(rig.defaults.stringArray(forKey: "shelfPaths") == ["alpha-renamed.txt", "gone.txt", "beta.txt"].map(rig.path))
        // Records that cannot be read cost the bookmarks, not the shelf.
        rig.shelf.stop()
        rig.defaults.set(Data("not a property list".utf8), forKey: "shelfRecords")
        rig.relaunch()
        await rig.expect(["alpha-renamed.txt", "gone.txt", "beta.txt"], notFound: ["gone.txt"])
    }
}

@MainActor
private final class ShelfRig {
    private(set) var shelf: ShelfSource
    let defaults: UserDefaults = MemoryDefaults()
    private let folder: URL
    private let host = ActivityHost(controller: IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                                                 behavior: IslandBehavior(haptics: false), motion: MotionSystem()))

    init() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-shelf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        // As Finder names it: the temporary folder is reached through a link.
        folder = URL(fileURLWithPath: try #require(try temporary.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath))
        shelf = ShelfSource(defaults: defaults, captures: folder.appendingPathComponent("Clipboard"))
        shelf.start(host)
    }

    func close() {
        shelf.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    func restart() {
        shelf.stop()
        shelf.start(host)
    }

    func relaunch() {
        shelf = ShelfSource(defaults: defaults, captures: folder.appendingPathComponent("Clipboard"))
        shelf.start(host)
    }

    var items: [ShelfItem] { shelf.shelf.items }

    /// The saved bookmarks, in shelf order.
    var bookmarks: [Data?] {
        let records = defaults.data(forKey: "shelfRecords").flatMap { try? PropertyListDecoder().decode([ShelfRecord].self, from: $0) }
        return (records ?? []).map(\.bookmark)
    }

    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    func path(_ name: String) -> String { file(name).path }

    func write(_ name: String) throws {
        try FileManager.default.createDirectory(at: file(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(name.utf8).write(to: file(name))
    }

    func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(at: file(name), withIntermediateDirectories: false)
    }

    func move(_ name: String, to newName: String) throws {
        try #require(rename(path(name), path(newName)) == 0)
    }

    func delete(_ name: String) throws {
        try FileManager.default.removeItem(at: file(name))
    }

    /// Makes these files (a name that ends in "/" is a folder), drops them on the shelf and waits
    /// for the checks a drop starts.
    func shelve(_ names: [String]) async throws {
        for name in names { if name.hasSuffix("/") { try makeFolder(name) } else { try write(name) } }
        #expect(shelf.add(names.map(file)).count == names.count)
        await expect(names.map { file($0).lastPathComponent }, until: { self.bookmarks.compactMap { $0 }.count == names.count })
    }

    /// Checks the shelf again and again, as the open shelf does, until it shows these names with
    /// exactly `notFound` not available.
    func expect(_ names: [String], notFound: [String] = [], until ready: () -> Bool = { true },
                sourceLocation: SourceLocation = #_sourceLocation) async {
        func isDone() -> Bool {
            items.map(\.name) == names && items.filter { !$0.isAvailable }.map(\.name) == notFound && ready()
        }
        await until {
            if isDone() { return true }
            shelf.revalidate()
            return false
        }
        #expect(items.map(\.name) == names, sourceLocation: sourceLocation)
        #expect(items.filter { !$0.isAvailable }.map(\.name) == notFound, sourceLocation: sourceLocation)
        #expect(ready(), sourceLocation: sourceLocation)
    }
}
