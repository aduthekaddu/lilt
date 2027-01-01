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

        @Test func groupPickupAndEmptySpace() async throws {
            let island = PointedIsland()
            defer { island.close() }
            island.controller.send(.upsert(Activity(id: IslandModel.shelfID, source: "test", priority: .background,
                                                    content: OpenPage.shelf(1...3), startedAt: Date()), alert: false))
            await island.open()
            let first = island.body(fromRight: 354, fromTop: 70)
            await island.pointer.click(first, modifiers: .command)
            #expect(await island.pointer.spoken().map(\.words).contains("1 selected"))
            await island.pointer.click(island.body(fromRight: 210, fromTop: 70), modifiers: .shift)
            #expect(await island.pointer.spoken().map(\.words).contains("3 selected"))
            await island.pointer.click(first, modifiers: .command)
            #expect(await island.pointer.spoken().map(\.words).contains("2 selected"))
            await island.pointer.click(island.body(fromRight: 60, fromTop: 70))
            #expect(island.controller.model.isExpanded)
            #expect(island.controller.model.shelfSelection.paths.isEmpty)
        }

        @Test func aLinkOffersItsAddressAndItsFile() async throws {
            let file = ShelfItem(path: "/tmp/guide.webloc", name: "guide.webloc", isDirectory: false,
                                 link: URL(string: "https://example.org/guide"))
            let pointer = OffscreenPointer(ShelfItemView(item: file), size: ShelfItemView.tileSize)
            defer { pointer.close() }
            await pointer.settle()
            let menu = try #require(pointer.contextMenu(at: CGPoint(x: 32, y: 38)))
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) ==
                    ["Open Link", "Copy Link", "Copy as Text", "Show in Finder", "Remove from Shelf"])
        }

        /// The pointer comes from the middle of the tile, as it does to reach a button that is only
        /// there while the pointer is on the tile.
        @Test func theRemoveButtonStaysUnderThePointerAndIsEasyToHit() async {
            let actions = IslandActions()
            var removed: [String] = []
            actions.removeShelfItems = { removed.append(contentsOf: $0) }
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
            actions.removeShelfItems = { done += $0.map { "remove \($0)" } }
            let file = ShelfItem(path: "/tmp/lilt-no-such-file.txt", name: "report.txt", isDirectory: false, isAvailable: isAvailable)
            let view = ShelfItemView(item: file).environment(\.islandActions, actions).padding(Self.margin)
            let pointer = OffscreenPointer(view, size: CGSize(width: Self.tile.width + 2 * Self.margin, height: Self.tile.height + 2 * Self.margin))
            defer { pointer.close() }
            await pointer.settle()

            #expect(pointer.contextMenu(at: CGPoint(x: 2, y: 2)) == nil)
            let menu = try #require(pointer.contextMenu(at: CGPoint(x: Self.tile.midX, y: Self.tile.midY)))
            let items = menu.items.filter { !$0.isSeparatorItem }
            let expectedTitles = isAvailable ? ["Open", "Transform", "Show in Finder", "Remove from Shelf"]
                : ["Open", "Show in Finder", "Remove from Shelf"]
            let expectedEnabled = isAvailable ? [true, true, true, true] : [false, false, true]
            #expect(items.map(\.title) == expectedTitles)
            #expect(items.map(\.isEnabled) == expectedEnabled)
            if isAvailable {
                let transformSubmenu = try #require(items.first { $0.title == "Transform" }?.submenu)
                #expect(transformSubmenu.items.map(\.title) == ["Compress to Zip"])
            }
            if #available(macOS 14.4, *) { #expect(items.last?.subtitle == (isAvailable ? "The file stays where it is" : nil)) }
            for item in items where item.isEnabled && item.submenu == nil {
                NSApp.sendAction(try #require(item.action), to: item.target, from: item)
            }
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

        /// What the shelf shows of so many files: the words above them, the tiles and the arrows, from the left.
        private func shown(files: Int, openSize: OpenSize, dropping: Bool = false) async -> [String] {
            let island = OpenIsland(.home, openSize: openSize)
            defer { island.close() }
            island.controller.send(.upsert(Activity(id: IslandModel.shelfID, source: "test", priority: .background,
                                                    content: OpenPage.shelf(1...files), startedAt: Date()), alert: false))
            island.controller.send(dropping ? .dragEntered : .selectPage(.activity(IslandModel.shelfID)))
            let spoken = await island.spoken()
            let row = spoken.sorted { $0.frame.minX < $1.frame.minX }.map(\.words)
                .filter { $0.hasSuffix(".txt, text") || $0.hasSuffix(" older") || $0 == "Newer" }
            return spoken.map(\.words).filter { $0.contains("·") } + row
        }

        @Test(arguments: OpenSize.allCases) func fiveFilesFitWithoutAnArrow(openSize: OpenSize) async {
            let tiles = (1...5).map { "\($0).txt, text" }
            #expect(await shown(files: 5, openSize: openSize) == ["5 files · drag out to use"] + tiles)
            #expect(await shown(files: 6, openSize: openSize) == ["6 files · 1 of 2", "2 older"] + tiles.dropFirst(2) + ["6.txt, text"])
        }

        /// Dropped files land where the target was, so it stands behind the files that fit before it.
        @Test func theDropTargetStandsWhereTheNextFileGoes() async {
            #expect(await shown(files: 4, openSize: .standard, dropping: true) == (1...4).map { "\($0).txt, text" })
            #expect(await shown(files: 5, openSize: .standard, dropping: true) == ["2 older"] + (3...5).map { "\($0).txt, text" })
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
