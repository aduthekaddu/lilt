import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

extension PointerTests {
    /// What Lilt hands to Shottr, from the real menus. Shottr itself is not opened.
    @MainActor
    @Suite("Shottr")
    struct ShottrTests {
        private static let title = "Edit in Shottr"

        private func choose(_ menu: NSMenu) throws {
            let item = try #require(menu.items.first { $0.title == Self.title })
            NSApp.sendAction(try #require(item.action), to: item.target, from: item)
        }

        @Test func aPictureOnTheShelfGoesToShottr() async throws {
            let actions = IslandActions()
            var opened: [URL] = []
            actions.shottr = { Shottr { opened += $0 } }
            func menu(_ name: String) async throws -> (NSMenu, OffscreenPointer) {
                let view = ShelfItemView(item: ShelfItem(path: "/tmp/\(name)", name: name, isDirectory: false)).environment(\.islandActions, actions)
                let pointer = OffscreenPointer(view, size: ShelfItemView.tileSize)
                await pointer.settle()
                return (try #require(pointer.contextMenu(at: CGPoint(x: 32, y: 38))), pointer)
            }
            for name in ["report.pdf", "photo.heic", "notes.txt"] {
                let (menu, pointer) = try await menu(name)
                #expect(!menu.items.contains { $0.title == Self.title }, "\(name)")
                pointer.close()
            }
            let (picture, pointer) = try await menu("Shot.PNG")
            defer { pointer.close() }
            try choose(picture)
            await pointer.settle()
            #expect(opened == [URL(fileURLWithPath: "/tmp/Shot.PNG")])

            actions.shottr = { nil }
            let (without, other) = try await menu("Shot.PNG")
            defer { other.close() }
            #expect(!without.items.contains { $0.title == Self.title })
        }

        /// Saving there must not change the history's own file, and the clipboard keeps what is on it.
        @Test(arguments: [true, false])
        func aCopiedPictureGoesThereAsACopy(isThere: Bool) async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-shottr-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let own = folder.appendingPathComponent("kept.png"), picture = Data("a picture".utf8)
            if isThere { try picture.write(to: own) }
            let island = PointedIsland()
            defer { island.close() }
            let clip = ClipboardItem(kind: .image(pixelWidth: 640, pixelHeight: 400), text: own.path, preview: "Image 640×400", copiedAt: Date())
            var opened: [URL] = [], isCopied = false
            island.actions.copyClipboardItem = { _ in isCopied = true; return true }
            island.actions.shottr = { Shottr { opened += $0 } }
            island.controller.send(.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                                    content: .clipboard(ClipboardContent(items: [clip])), startedAt: Date()), alert: false))
            await island.open()
            island.controller.send(.pointerEntered)
            island.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
            await island.pointer.settle(0.4)
            let host = try #require(island.pointer.panel.contentView)
            let places = stride(from: 60.0, to: 420, by: 60).map { CGPoint(x: host.bounds.midX - 240 + $0 * 0.2, y: 60 + $0 * 0.3) }
            let menu = try #require(places.lazy.compactMap { island.pointer.contextMenu(at: $0) }.first { $0.items.contains { $0.title == Self.title } })
            try choose(menu)
            await island.pointer.settle()
            defer { for copy in opened { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) } }
            #expect(!isCopied && opened.count == (isThere ? 1 : 0))
            guard isThere, let copy = opened.first else { return }
            #expect(copy.isFileURL && copy.pathExtension == "png" && copy.path != own.path)
            #expect(try Data(contentsOf: copy) == picture)
            try Data("drawn on".utf8).write(to: copy)
            #expect(try Data(contentsOf: own) == picture)
        }
    }
}
