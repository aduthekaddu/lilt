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

        @MainActor func source() -> ClipboardSource {
            let controller = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false),
                                              motion: MotionSystem())
            let source = ClipboardSource(pasteboard: pasteboard, storageDirectory: storage, imageDirectory: images)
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

        chmod(desk.storage.path, 0o700)
        source.stop()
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
