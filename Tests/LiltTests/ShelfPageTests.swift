import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The shelf's page as a person with a pointer uses it.
@MainActor
@Suite("Shelf page", .serialized)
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

    /// Lilt is never the active app, and AppKit shows an inactive app's tooltips only if asked to.
    @Test func tooltipsShowWhileAnotherAppIsActive() {
        let panel = IslandPanel(frame: NSRect(x: -30000, y: -30000, width: 10, height: 10))
        defer { panel.close() }
        #expect(panel.allowsToolTipsWhenApplicationIsInactive)
    }
}
