import Foundation

/// One page of the open shelf. Pages count from the newest files backwards.
public struct ShelfPage: Equatable, Sendable {
    /// Counted from 1.
    public let number: Int
    public let count: Int
    /// The files on it, as indices into the shelf's items (oldest first).
    public let items: Range<Int>

    /// The page `turned` pages back from the newest, or the oldest there is.
    public init(turned: Int, files: Int, perPage: Int) {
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
