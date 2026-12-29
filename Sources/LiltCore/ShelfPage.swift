import Foundation

/// The row the open shelf's tiles stand in, in points.
public struct ShelfRow: Equatable, Sendable {
    public var width: Double
    /// The width of one tile.
    public var tile: Double
    public var gap: Double

    public init(width: Double, tile: Double, gap: Double) {
        self.width = width
        self.tile = tile
        self.gap = gap
    }

    func holds(_ tiles: Int) -> Bool { Double(tiles) * (tile + gap) - gap <= width }
}

/// One page of the open shelf. Pages count from the newest files backwards.
public struct ShelfPage: Equatable, Sendable {
    /// Counted from 1.
    public let number: Int
    public let count: Int
    /// The files on it, as indices into the shelf's items (oldest first).
    public let items: Range<Int>

    /// Files that all fit the row are one page. Otherwise a page has four tiles, which leaves room
    /// for an arrow on both sides.
    private static let tiles = 4

    /// The page `turned` pages back from the newest, or the oldest there is. While `dropping`, the
    /// target is a tile behind the files, where the next file goes.
    public init(turned: Int, files: Int, dropping: Bool, row: ShelfRow) {
        let target = dropping ? 1 : 0
        let perPage = row.holds(files + target) ? max(1, files) : Self.tiles - target
        count = max(1, (files + perPage - 1) / perPage)
        number = min(max(0, turned), count - 1) + 1
        let end = max(0, files - (number - 1) * perPage)
        items = max(0, end - perPage)..<end
    }
}

extension ShelfContent {
    /// The line above the files: what was just removed, or how many files there are and which
    /// page of them this is.
    public func summary(_ page: ShelfPage) -> String {
        if removed > 0 {
            return removed == 1 ? "1 file removed, original kept" : "\(removed) files removed, originals kept"
        }
        let files = items.count == 1 ? "1 file" : "\(items.count) files"
        return page.count > 1 ? "\(files) · \(page.number) of \(page.count)" : "\(files) · drag out to use"
    }
}
