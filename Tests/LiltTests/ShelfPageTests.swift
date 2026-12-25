import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

extension PointerTests {
    /// The shelf's page as a person with a pointer uses it.
    @MainActor
    @Suite("Shelf page")
    struct ShelfPageTests {
        private static let margin: CGFloat = 12
        private static let tile = CGRect(origin: CGPoint(x: margin, y: margin), size: ShelfItemView.tileSize)

        /// The pointer comes from the middle of the tile, as it does to reach a button that is only
        /// there while the pointer is on the tile.
        @Test func theRemoveButtonStaysUnderThePointerAndIsEasyToHit() async {
            let actions = IslandActions()
            var removed: [String] = []
            actions.removeShelfItem = { removed.append($0) }
            let file = ShelfItem(path: "/tmp/lilt-no-such-file.txt", name: "report.txt", isDirectory: false)
            let view = ShelfItemView(item: file).environment(\.islandActions, actions).padding(Self.margin)
            let pointer = OffscreenPointer(view, size: CGSize(width: Self.tile.width + 2 * Self.margin, height: Self.tile.height + 2 * Self.margin))
            defer { pointer.close() }
            await pointer.settle()

            // Across and down through the button, in from the tile's corner and out past it.
            let inward = stride(from: -8, through: 28, by: 4).map { CGFloat($0) }
            let across = inward.map { CGPoint(x: Self.tile.maxX - $0, y: Self.tile.minY + 8) }
            let down = inward.map { CGPoint(x: Self.tile.maxX - 8, y: Self.tile.minY + $0) }
            var hits: [CGPoint] = []
            for point in across + down {
                await pointer.move(to: CGPoint(x: Self.tile.midX, y: Self.tile.maxY - 8))
                await pointer.move(to: point)
                removed = []
                await pointer.click(point)
                if removed == [file.path] { hits.append(point) }
            }
            let width = (hits.map(\.x).max() ?? 0) - (hits.map(\.x).min() ?? 0)
            let height = (hits.map(\.y).max() ?? 0) - (hits.map(\.y).min() ?? 0)
            #expect(width >= 18 && height >= 18, "The button takes clicks over \(width) × \(height) pt.")
            #expect(hits.allSatisfy(Self.tile.contains), "Part of the button is off the tile: \(hits.filter { !Self.tile.contains($0) })")
        }

        @Test(arguments: [true, false])
        func aRightClickOnAFileOffersWhatCanBeDoneWithIt(isAvailable: Bool) async throws {
            let actions = IslandActions()
            var done: [String] = []
            actions.openShelfItem = { done.append("open \($0.name)") }
            actions.showShelfItemInFinder = { done.append("show \($0.name)") }
            actions.removeShelfItem = { done.append("remove \($0)") }
            let file = ShelfItem(path: "/tmp/lilt-no-such-file.txt", name: "report.txt", isDirectory: false, isAvailable: isAvailable)
            let view = ShelfItemView(item: file).environment(\.islandActions, actions).padding(Self.margin)
            let pointer = OffscreenPointer(view, size: CGSize(width: Self.tile.width + 2 * Self.margin, height: Self.tile.height + 2 * Self.margin))
            defer { pointer.close() }
            await pointer.settle()

            #expect(pointer.contextMenu(at: CGPoint(x: 2, y: 2)) == nil)
            let menu = try #require(pointer.contextMenu(at: CGPoint(x: Self.tile.midX, y: Self.tile.midY)))
            let items = menu.items.filter { !$0.isSeparatorItem }
            #expect(items.map(\.title) == ["Open", "Show in Finder", "Remove from Shelf"])
            #expect(items.map(\.isEnabled) == [isAvailable, isAvailable, true])
            if #available(macOS 14.4, *) { #expect(items.last?.subtitle == (isAvailable ? "The file stays where it is" : nil)) }
            for item in items where item.isEnabled { NSApp.sendAction(try #require(item.action), to: item.target, from: item) }
            await pointer.settle()
            #expect(done == (isAvailable ? ["open report.txt", "show report.txt"] : []) + ["remove /tmp/lilt-no-such-file.txt"])
        }

        /// "Clear" and "Undo" are pills in the page's first row, "Undo" on the left.
        @Test func clearingIsUndoneInPlaceAndASecondPressOfClearIsNot() async throws {
            let island = PointedIsland()
            defer { island.close() }
            let names = ["a", "b", "c", "d", "e"].map { "lilt-no-such-file-\($0).txt" }
            island.shelf.add(names.map { URL(fileURLWithPath: "/tmp/\($0)") })
            await island.open()
            let shelfPage = island.controller.model.expansion.page
            #expect(shelfPage == .activity(IslandModel.shelfID))
            let clear = island.body(fromRight: 26, fromTop: 13)
            let undo = island.body(fromRight: 26 + 60, fromTop: 13)

            await island.controller.isStillOpen(after: { await island.pointer.click(clear) })
            #expect(island.shelf.shelf == ShelfContent(items: [], removed: 5))
            await island.controller.isStillOpen(after: { await island.pointer.click(clear) })
            #expect(island.shelf.shelf == ShelfContent(items: [], removed: 5))
            #expect(island.controller.model.expansion.page == shelfPage)

            await island.pointer.settle(0.2)
            await island.pointer.click(undo)
            #expect(island.shelf.shelf.items.map(\.name) == names)
            #expect(island.shelf.shelf.removed == 0)
            #expect(island.controller.model.expansion.page == shelfPage)
        }

        /// Lilt is never the active app, and AppKit shows an inactive app's tooltips only if asked to.
        @Test func tooltipsShowWhileAnotherAppIsActive() {
            let panel = IslandPanel(frame: NSRect(x: -30000, y: -30000, width: 10, height: 10))
            defer { panel.close() }
            #expect(panel.allowsToolTipsWhenApplicationIsInactive)
        }
    }
}

extension IslandController {
    /// A click that no control takes closes the island.
    fileprivate func isStillOpen(after action: () async -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
        await action()
        #expect(model.isExpanded, sourceLocation: sourceLocation)
    }
}
