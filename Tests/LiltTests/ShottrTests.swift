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

        /// Saving there must not change the history's own file, so the picture goes over the clipboard.
        @Test(arguments: [true, false])
        func aCopiedPictureGoesThereOverTheClipboard(isThere: Bool) async throws {
            let island = PointedIsland()
            defer { island.close() }
            let clip = ClipboardItem(kind: .image(pixelWidth: 640, pixelHeight: 400), text: "/tmp/lilt-no-such.png", preview: "Image 640×400", copiedAt: Date())
            var done: [String] = []
            island.actions.copyClipboardItem = { done.append($0 == clip.id ? "copy" : "other"); return isThere }
            island.actions.shottr = { Shottr { done += $0.map(\.absoluteString) } }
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
            #expect(done == (isThere ? ["copy", "shottr://load/clipboard"] : ["copy"]))
        }
    }
}
