import AppKit
import Foundation
import Testing
@testable import Lilt
import LiltCore

/// The clipboard history on disk, with a pasteboard and folders of the test's own.
@MainActor
struct ClipboardSourceTests {
    private final class Desk {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltClipboard-\(UUID().uuidString)", isDirectory: true)
        let pasteboard = NSPasteboard.withUniqueName()
        var storage: URL { folder.appendingPathComponent("storage", isDirectory: true) }
        var images: URL { folder.appendingPathComponent("images", isDirectory: true) }

        deinit {
            pasteboard.releaseGlobally()
            chmod(folder.appendingPathComponent("storage").path, 0o700)
            try? FileManager.default.removeItem(at: folder)
        }

        var pictures: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []).sorted()
        }

        var app = ClipboardSource.SourceApp(bundleID: "com.apple.Safari", name: "Safari")

        func copy(_ text: String, as type: NSPasteboard.PasteboardType = .string) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            if type != .string { pasteboard.setString("", forType: type) }
        }

        @MainActor func source() -> ClipboardSource {
            let controller = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false),
                                              motion: MotionSystem())
            let source = ClipboardSource(pasteboard: pasteboard, storageDirectory: storage, imageDirectory: images,
                                         frontApp: { [unowned self] in app })
            source.start(ActivityHost(controller: controller))
            return source
        }

        /// Copies a picture of one shade, as an app would, and waits until the history has it.
        @MainActor func copyPicture(_ shade: CGFloat, to source: ClipboardSource) async throws -> ClipboardItem {
            let before = source.content.items.count
            let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                NSColor(white: shade, alpha: 1).setFill()
                rect.fill()
                return true
            }
            pasteboard.clearContents()
            pasteboard.setData(try #require(image.tiffRepresentation), forType: .tiff)
            source.refreshNow()
            #expect(await until { source.content.items.count == before + 1 })
            return try #require(source.content.items.first { $0.cachedImagePath != nil })
        }
    }

    @Test func aPictureWhoseFileIsGoneLeavesTheClipboardAlone() async throws {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        let picture = try await desk.copyPicture(0.5, to: source)
        try FileManager.default.removeItem(atPath: picture.text)

        desk.pasteboard.clearContents()
        desk.pasteboard.setString("keep-current-clip", forType: .string)
        #expect(!source.copy(picture.id))
        #expect(desk.pasteboard.string(forType: .string) == "keep-current-clip")
    }

    @Test func aPictureStaysWhenTheHistoryWithoutItCannotBeSaved() async throws {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        _ = try await desk.copyPicture(0.5, to: source)
        #expect(desk.pictures.count == 1)

        // The saved history still names it, and is what the next launch reads.
        chmod(desk.storage.path, 0o500)
        source.clearUnpinned()
        source.send(.undoExpired(number: 1))
        #expect(source.content.items.isEmpty)
        #expect(source.content.removed == 0)
        #expect(desk.pictures.count == 1)

        source.stop()
        chmod(desk.storage.path, 0o700)
        let next = desk.source()
        defer { next.stop() }
        #expect(next.content.items.count == 1)
    }

    @Test func aPictureGoesOnceUndoIsOver() async throws {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        _ = try await desk.copyPicture(0.5, to: source)
        source.clearUnpinned()
        #expect(desk.pictures.count == 1)
        source.send(.undoExpired(number: 1))
        #expect(desk.pictures.isEmpty)
    }

    @Test func aLaunchDeletesOnlyThePicturesTheHistoryDoesNotName() async throws {
        let desk = Desk()
        let first = desk.source()
        let picture = try await desk.copyPicture(0.5, to: first)
        first.stop()
        try Data("left behind".utf8).write(to: desk.images.appendingPathComponent("clip-orphan.png"))
        try Data("not ours".utf8).write(to: desk.images.appendingPathComponent("other.png"))

        let second = desk.source()
        defer { second.stop() }
        let named = URL(fileURLWithPath: picture.text).lastPathComponent
        #expect(await until { !desk.pictures.contains("clip-orphan.png") })
        #expect(desk.pictures == [named, "other.png"].sorted())
        #expect(second.content.items.map(\.id) == [picture.id])
    }

    @Test func aHistoryThatCannotBeReadKeepsItsPictures() async throws {
        let desk = Desk()
        let first = desk.source()
        _ = try await desk.copyPicture(0.5, to: first)
        first.stop()
        try Data("not json".utf8).write(to: desk.storage.appendingPathComponent("clipboard-history.json"))

        let second = desk.source()
        // One copied now is stored after any sweep.
        _ = try await desk.copyPicture(0.9, to: second)
        second.stop()
        #expect(desk.pictures.count == 2)
    }

    /// A later Lilt may have written it, or the file may be damaged. Either way it is the user's.
    @Test func whatCannotBeReadIsPutAsideAndNotWrittenOver() async throws {
        let desk = Desk()
        let first = desk.source()
        let picture = try await desk.copyPicture(0.5, to: first)
        first.stop()
        let history = desk.storage.appendingPathComponent("clipboard-history.json"), note = desk.storage.appendingPathComponent("scratchpad.txt")
        let damaged = Data("?".utf8) + (try Data(contentsOf: history)), noText = Data([0xFF, 0xFE, 0x00, 0xD8])
        try damaged.write(to: history)
        try noText.write(to: note)

        let second = desk.source()
        _ = try await desk.copyPicture(0.9, to: second)
        second.updateScratchpad("a new note")
        second.stop()
        try Data("left behind".utf8).write(to: desk.images.appendingPathComponent("clip-orphan.png"))

        let third = desk.source()
        defer { third.stop() }
        #expect(await until { !desk.pictures.contains("clip-orphan.png") })
        #expect(third.content.items.count == 1)
        #expect(third.content.scratchpad == "a new note")
        #expect(try Data(contentsOf: desk.storage.appendingPathComponent("clipboard-history.unreadable.json")) == damaged)
        #expect(try Data(contentsOf: desk.storage.appendingPathComponent("scratchpad.unreadable.txt")) == noText)
        #expect(desk.pictures.contains(URL(fileURLWithPath: picture.text).lastPathComponent), "the history put aside names it")

        // Whoever clears the history does not want the old one kept either.
        third.clearUnpinned()
        #expect(!FileManager.default.fileExists(atPath: desk.storage.appendingPathComponent("clipboard-history.unreadable.json").path))
    }

    @Test func aSaveThatFailedIsTriedAgain() async throws {
        let desk = Desk()
        let source = desk.source()
        let picture = try await desk.copyPicture(0.5, to: source)
        source.updateScratchpad("first")
        chmod(desk.storage.path, 0o500)
        source.updateScratchpad("first and second")
        source.togglePin(picture.id)
        chmod(desk.storage.path, 0o700)
        source.stop()

        let next = desk.source()
        defer { next.stop() }
        #expect(next.content.scratchpad == "first and second")
        #expect(next.content.items.first?.isPinned == true)
    }

    @Test func whatIsNotSavedIsSaidUntilItIs() {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        source.updateScratchpad("first")
        #expect(!source.content.isUnsaved)
        chmod(desk.storage.path, 0o500)
        source.updateScratchpad("second")
        #expect(source.content.isUnsaved)
        chmod(desk.storage.path, 0o700)
        source.updateScratchpad("third")
        #expect(!source.content.isUnsaved)
    }

    /// One too long to keep is left out: a clip that comes back without its end is worse than none.
    @Test func aLongClipIsKeptWhole() {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        let long = String(repeating: "word ", count: 6_000) + "end"
        desk.copy(long)
        source.refreshNow()
        #expect(source.content.items.map(\.text) == [long])
        desk.copy(String(repeating: "a", count: ClipboardContent.maximumClipLength + 1))
        source.refreshNow()
        #expect(source.content.items.map(\.text) == [long])
    }

    /// What a clip becomes goes on the pasteboard as Lilt's own: the clip stays as it was, and no new clip comes of it (#255).
    @Test func aTurnedClipIsCopiedAndTheHistoryStaysAsItWas() throws {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        let json = #"{"name":"Lilt","tags":["notch"]}"#
        desk.copy(json)
        source.refreshNow()
        let clip = try #require(source.content.items.first)
        #expect(source.copyTurned(clip.id, .formatJSON))
        #expect(desk.pasteboard.string(forType: .string) == "{\n  \"name\": \"Lilt\",\n  \"tags\": [\n    \"notch\"\n  ]\n}")
        source.refreshNow()
        #expect(source.content.items.map(\.text) == [json])

        // A turn that does not fit leaves the pasteboard alone.
        #expect(!source.copyTurned(clip.id, .decodeJWT))
        #expect(!source.copyTurned(UUID(), .formatJSON))
        #expect(desk.pasteboard.string(forType: .string)?.hasPrefix("{\n") == true)
    }

    /// Many password managers do not mark what they copy, and it is found only after the next app is in front.
    @Test func aPasswordIsNotKeptWhenItsAppIsLeftAtOnce() {
        let desk = Desk()
        desk.app = .init(bundleID: "com.apple.Passwords", name: "Passwords")
        let source = desk.source()
        defer { source.stop() }
        desk.copy("hunter2")
        desk.app = .init(bundleID: "com.apple.TextEdit", name: "TextEdit")
        source.appChanged()
        #expect(source.content.items.isEmpty)

        // The look on a timer can come before the news that the app changed.
        desk.app = .init(bundleID: "com.apple.Passwords", name: "Passwords")
        source.appChanged()
        desk.copy("hunter3")
        desk.app = .init(bundleID: "com.apple.TextEdit", name: "TextEdit")
        source.refreshNow()
        source.appChanged()
        #expect(source.content.items.isEmpty)
    }

    @Test func aClipIsSaidToComeFromTheAppItWasCopiedIn() {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        desk.copy("from Safari")
        desk.app = .init(bundleID: "com.apple.TextEdit", name: "TextEdit")
        source.appChanged()
        desk.copy("from TextEdit")
        source.refreshNow()
        #expect(source.content.items.map(\.sourceApp) == ["TextEdit", "Safari"])
    }

    /// Copies a password the moment someone asks which file the clip before it is.
    private final class Hasty: NSObject, NSPasteboardItemDataProvider {
        let desk: Desk
        init(_ desk: Desk) { self.desk = desk }
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            desk.copy("hunter2", as: .init("org.nspasteboard.ConcealedType"))
        }
    }

    @Test func aPasswordCopiedWhileTheClipBeforeItIsReadIsNotKept() {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        let hasty = Hasty(desk), promised = NSPasteboardItem()
        promised.setDataProvider(hasty, forTypes: [.fileURL, .string])
        desk.pasteboard.clearContents()
        desk.pasteboard.writeObjects([promised])
        source.refreshNow()
        #expect(desk.pasteboard.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        #expect(source.content.items.isEmpty)
    }

    @Test func onlyTheOwnerCanReadWhatIsStored() async throws {
        let desk = Desk()
        let source = desk.source()
        defer { source.stop() }
        let picture = try await desk.copyPicture(0.5, to: source)
        source.updateScratchpad("a note")
        for path in [picture.text, desk.storage.appendingPathComponent("clipboard-history.json").path,
                     desk.storage.appendingPathComponent("scratchpad.txt").path] {
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(mode == 0o600, "\(path)")
        }
    }

    @Test func aTestCopyKeepsAHistoryOfItsOwn() {
        #expect(ClipboardSource.storageDirectory(bundleID: "dev.lilt.Lilt").lastPathComponent == "Lilt")
        #expect(ClipboardSource.storageDirectory(bundleID: nil).lastPathComponent == "Lilt")
        #expect(ClipboardSource.storageDirectory(bundleID: "dev.lilt.nightly").lastPathComponent == "dev.lilt.nightly")
        #expect(ClipboardSource.imageDirectory(bundleID: "dev.lilt.Lilt") != ClipboardSource.imageDirectory(bundleID: "dev.lilt.nightly"))
    }
}
