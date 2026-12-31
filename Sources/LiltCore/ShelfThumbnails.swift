import Foundation
import UniformTypeIdentifiers

/// What a shelf tile shows and says for a file, decided from its name alone (no file access).
public enum ShelfFile {
    /// Whether the tile asks QuickLook for a thumbnail: images, PDFs and videos. Folders and
    /// every other file (archives, audio, binaries) keep their icon, so most files cost nothing.
    public static func wantsThumbnail(name: String, isDirectory: Bool) -> Bool {
        guard !isDirectory else { return false }
        let type = type(name: name, isDirectory: false)
        return type.conforms(to: .image) || type.conforms(to: .pdf) || type.conforms(to: .movie)
    }

    /// The file's kind as Finder names it ("PDF document", "PNG image", "Folder"), for VoiceOver.
    public static func kind(name: String, isDirectory: Bool) -> String {
        let type = type(name: name, isDirectory: isDirectory)
        // The name of a file without a known ending says nothing.
        let said = type.isDynamic || type == .data ? nil : type.localizedDescription
        return said ?? (isDirectory ? "Folder" : "Document")
    }

    /// What VoiceOver reads for a tile: the file's name and its kind, never its path, and whether
    /// it cannot be found.
    public static func spokenLabel(for item: ShelfItem) -> String {
        let label = item.link?.host.map { "\($0), link" } ?? "\(item.name), \(kind(name: item.name, isDirectory: item.isDirectory))"
        return label + (item.isAvailable ? "" : ", \(notFound)")
    }

    /// What a tile says in place of the name's second line when its file is not available.
    public static let notFound = "Not found"

    /// What becomes of a file taken off the shelf.
    public static let staysInPlace = "The file stays where it is"

    /// Whether a path is in a Trash: the user's, iCloud Drive's or another volume's.
    public static func isInTrash(_ path: String) -> Bool {
        (path as NSString).pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// What the file is, as far as its name tells. Nothing is read from disk.
    public static func type(name: String, isDirectory: Bool) -> UTType {
        let ext = (name as NSString).pathExtension
        guard isDirectory else { return UTType(filenameExtension: ext) ?? .data }
        // A package (an app, a bundle) is a folder on disk but not to the person using it.
        guard let package = UTType(filenameExtension: ext, conformingTo: .package), !package.isDynamic else { return .folder }
        return package
    }
}

/// A tile's caption, in at most two lines. `fits` says whether a string fits on one line of the tile.
/// The first line is a prefix of the name, broken at a space when the prefix has one. The second
/// line is the rest, shortened in the middle only when that rest does not fit, so the name's end
/// stays visible. A name that fits on one line is one line. The first line never carries an ellipsis.
public enum ShelfName {
    public static func lines(_ name: String, fits: (String) -> Bool) -> [String] {
        if name.isEmpty || fits(name) { return [name] }
        let chars = Array(name)
        guard chars.count > 1, fits(String(chars.prefix(1))) else { return [shortened(name, fits: fits)] }
        var low = 1
        var high = chars.count - 1
        var best = 1
        while low <= high {
            let mid = (low + high) / 2
            if fits(String(chars.prefix(mid))) {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        var split = best
        let prefix = chars.prefix(best)
        if let space = prefix.lastIndex(of: " "), space > prefix.startIndex {
            split = prefix.distance(from: prefix.startIndex, to: space)
        }
        let first = String(chars.prefix(split))
        var rest = String(chars.dropFirst(split))
        if rest.first == " " { rest.removeFirst() }
        if rest.isEmpty { return [first] }
        if fits(rest) { return [first, rest] }
        return [first, shortened(rest, fits: fits)]
    }

    /// `text` if it fits, otherwise the same words with an ellipsis in the middle.
    public static func shortened(_ text: String, fits: (String) -> Bool) -> String {
        if text.isEmpty || fits(text) { return text }
        let chars = Array(text)
        let mark = "…"
        guard fits(mark) else { return mark }
        var best = mark
        var low = 2
        var high = chars.count
        while low <= high {
            let keep = (low + high) / 2
            let tail = keep / 2
            let head = keep - tail
            let candidate = String(chars.prefix(head)) + mark + String(chars.suffix(tail))
            if head >= 1, tail >= 1, fits(candidate) {
                best = candidate
                low = keep + 1
            } else {
                high = keep - 1
            }
        }
        return best
    }
}

/// Which thumbnail a shelf tile shows: one per file and size.
public struct ThumbnailKey: Hashable, Sendable {
    public let path: String
    /// Pixels on each side: the tile's side in points times the display's scale, rounded up.
    public let pixels: Int

    public init(path: String, side: Double, scale: Double) {
        self.path = path
        pixels = max(1, Int((side * max(1, scale)).rounded(.up)))
    }
}

/// How much `ThumbnailCache` keeps.
public struct ThumbnailLimits: Equatable, Sendable {
    public var count: Int
    public var bytes: Int

    public init(count: Int, bytes: Int) {
        self.count = count
        self.bytes = bytes
    }

    /// Every file a full shelf can hold, in at most 2 MB.
    public static let shelf = ThumbnailLimits(count: ShelfContent.maximumItems, bytes: 2 << 20)

    /// The memory a decoded thumbnail takes: four bytes a pixel. A huge size saturates at
    /// `Int.max` instead of trapping, and the cache then refuses to keep it.
    public static func bytes(width: Int, height: Int) -> Int {
        let pixelsWide = max(0, width)
        let pixelsHigh = max(0, height)
        let area = pixelsWide.multipliedReportingOverflow(by: pixelsHigh)
        if area.overflow { return Int.max }
        let bytes = area.partialValue.multipliedReportingOverflow(by: 4)
        return bytes.overflow ? Int.max : bytes.partialValue
    }
}

/// The thumbnails shelf tiles have shown, least recently used first out. A thumbnail is made at
/// the tile's size in pixels, so it is small (about 23 KB on a Retina display), and is kept per
/// file and size: a tile on another display, at another scale, gets its own. An entry remembers
/// the file's modification date, so an edited file is thumbnailed again.
public struct ThumbnailCache<Image> {
    public typealias Key = ThumbnailKey
    public typealias Limits = ThumbnailLimits

    private struct Entry {
        var image: Image
        var modified: Date?
        var bytes: Int
        var lastUse: UInt64
    }

    public let limits: Limits
    private var entries: [Key: Entry] = [:]
    private var clock: UInt64 = 0
    /// The memory all kept thumbnails take.
    public private(set) var bytes = 0
    public var count: Int { entries.count }

    public init(limits: Limits = .shelf) {
        self.limits = limits
    }

    /// The thumbnail for `key` if it was made from the file as it is now (`modified`), marking it used.
    public mutating func image(for key: Key, modified: Date?) -> Image? {
        guard var entry = entries[key], entry.modified == modified else { return nil }
        clock += 1
        entry.lastUse = clock
        entries[key] = entry
        return entry.image
    }

    /// The last thumbnail made for `key`, whatever the file's date, without marking it used: a tile
    /// shows it at once while it checks for a current one.
    public func peek(_ key: Key) -> Image? { entries[key]?.image }

    /// Keeps a thumbnail in place of any older one for its key, then drops the least recently used
    /// until both limits hold again. One larger than the whole budget is not kept. Returns the keys dropped.
    @discardableResult
    public mutating func store(_ image: Image, for key: Key, modified: Date?, bytes: Int) -> [Key] {
        remove(key)
        guard limits.count > 0, bytes <= limits.bytes else { return [] }
        clock += 1
        entries[key] = Entry(image: image, modified: modified, bytes: max(0, bytes), lastUse: clock)
        self.bytes += max(0, bytes)
        var dropped: [Key] = []
        while entries.count > limits.count || self.bytes > limits.bytes,
              let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            remove(oldest)
            dropped.append(oldest)
        }
        return dropped
    }

    public mutating func remove(_ key: Key) {
        if let entry = entries.removeValue(forKey: key) { bytes -= entry.bytes }
    }

    public mutating func removeAll() {
        entries = [:]
        bytes = 0
    }
}
