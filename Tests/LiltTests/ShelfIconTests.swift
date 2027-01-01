import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// What a tile shows before anything was read from its file. The first picture is taken in the same turn of
/// the main thread that makes the tile, so no read can have come back.
@MainActor
@Suite("Icons of files shown for the first time")
struct ShelfIconTests {
    enum Tile: CaseIterable { case shelf, tray }

    /// A name that ends in "/" is a folder.
    @Test(arguments: Tile.allCases, ["report.txt", "Budget.numbers", "README", "Photos/", "Lilt 1.0/", "Letter.rtfd/"])
    func aFileHasItsIconFromTheFirstFrame(tile: Tile, name: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-icon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let isDirectory = name.hasSuffix("/")
        let file = folder.appendingPathComponent(name, isDirectory: isDirectory)
        try FileManager.default.createDirectory(at: isDirectory ? file : folder, withIntermediateDirectories: true)
        if !isDirectory { try Data("lilt".utf8).write(to: file) }
        let item = ShelfItem(path: file.path, name: file.lastPathComponent, isDirectory: isDirectory)

        let view = show(item, on: tile)
        defer { view.close() }
        let first = try #require(view.picture)
        #expect(await until { FileIconCache.shared.cached(item.path) != nil })
        await view.settle(0.1)
        #expect(view.picture == first)
    }

    private func show(_ item: ShelfItem, on tile: Tile) -> OffscreenPointer {
        switch tile {
        case .shelf:
            return OffscreenPointer(ShelfItemView(item: item), size: ShelfItemView.tileSize)
        case .tray:
            let state = TrayState()
            state.isShown = true
            state.kept = [item]
            return OffscreenPointer(FloatingTrayView(state: state, drop: { _, _ in false }), size: FloatingTray.cardSize)
        }
    }
}
