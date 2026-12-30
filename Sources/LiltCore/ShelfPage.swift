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
    fileprivate static let tiles = 4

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

/// Paths survive a drop that changes the order and a turn to another page.
public struct ShelfSelection: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case only(String), toggle(String), extend(String), all, clear
        case turn(Int)
        case move(forward: Bool, row: ShelfRow)
    }

    public private(set) var paths: Set<String> = []
    public private(set) var focus: String?
    public private(set) var turned = 0
    private var anchor: String?

    public init() {}

    public func pickup(_ items: [ShelfItem], dragging item: ShelfItem? = nil) -> [ShelfItem] {
        if let item, !paths.contains(item.path) { return item.isAvailable ? [item] : [] }
        return items.filter { $0.isAvailable && paths.contains($0.path) }
    }

    mutating func reconcile(_ items: [ShelfItem]) {
        paths.formIntersection(items.map(\.path))
        if let focus, !paths.contains(focus) { self.focus = nil }
        if let anchor, !paths.contains(anchor) { self.anchor = nil }
        if items.isEmpty { turned = 0 }
    }

    public mutating func apply(_ action: Action, to items: [ShelfItem]) {
        let order = items.map(\.path)
        switch action {
        case .turn(let page):
            turned = page
            focus = nil
        case .clear:
            paths = []
            focus = nil
            anchor = nil
        case .all:
            paths = Set(order)
        case .only(let path):
            guard order.contains(path) else { return }
            (paths, focus, anchor) = ([path], path, path)
        case .toggle(let path):
            guard order.contains(path) else { return }
            if !paths.insert(path).inserted { paths.remove(path) }
            focus = nil
            anchor = paths.contains(path) ? path : order.last(where: paths.contains)
        case .extend(let path):
            guard let end = order.firstIndex(of: path) else { return }
            let start = anchor.flatMap(order.firstIndex) ?? end
            anchor = order[start]
            paths = Set(order[min(start, end)...max(start, end)])
            focus = nil
        case .move(let forward, let row):
            let page = ShelfPage(turned: turned, files: order.count, dropping: false, row: row)
            guard !page.items.isEmpty else { return }
            let current = focus.flatMap(order.firstIndex)
            let edge = forward ? page.items.lowerBound : page.items.upperBound - 1
            let next = current.map { min(max(0, $0 + (forward ? 1 : -1)), order.count - 1) } ?? edge
            turned = page.count == 1 ? 0 : (order.count - 1 - next) / ShelfPage.tiles
            focus = order[next]
            anchor = focus
            paths = [order[next]]
        }
    }
}
