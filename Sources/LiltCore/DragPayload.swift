import Foundation

/// What another app is dragging, as far as the shelf has to know.
public enum DragPayload {
    private static let files: Set<String> = ["public.file-url", "NSFilenamesPboardType"]

    /// Whether the drag carries files that are on this Mac. A tab, a link or a picture out of a web page can bring
    /// a file's type along for the Finder, but it also names the page it comes from, and files do not.
    public static func isFiles(types: [String], webAddress: String?) -> Bool {
        guard !files.isDisjoint(with: types) else { return false }
        let scheme = webAddress.flatMap { URL(string: $0)?.scheme?.lowercased() }
        return scheme == nil || scheme == "file"
    }
}
