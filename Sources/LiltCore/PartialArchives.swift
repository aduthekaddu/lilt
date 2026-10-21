import Foundation

/// Hidden partial archives Compress writes beside a destination on another volume, before the
/// finished copy is renamed into place. Each one is recorded while it exists and the record is
/// kept across launches, so files left by a quit, crash or force quit can be removed later;
/// only recorded paths whose name still carries the prefix are ever touched.
public struct PartialArchives: Equatable, Sendable {
    public static let prefix = ".lilt-archive-"

    /// Recorded by an earlier run and not yet removed.
    public private(set) var leftovers: Set<String>
    /// Recorded by this run, still being written.
    public private(set) var live: Set<String> = []

    public init(saved: [String]) {
        leftovers = Set(saved)
    }

    /// Whether `path` names one of these files: an absolute path whose last component starts
    /// with the prefix and has something after it.
    public static func isPartial(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix(prefix) && name.count > prefix.count
    }

    public mutating func record(_ path: String) {
        live.insert(path)
    }

    public mutating func forget(_ path: String) {
        live.remove(path)
        leftovers.remove(path)
    }

    /// The earlier run's files that may be removed, and forgets all of the earlier run's records.
    public mutating func takeLeftovers() -> [String] {
        defer { leftovers.removeAll() }
        return leftovers.filter(Self.isPartial).sorted()
    }

    /// This run's files that may be removed at quit, and forgets them.
    public mutating func takeLive() -> [String] {
        defer { live.removeAll() }
        return live.filter(Self.isPartial).sorted()
    }

    /// What to save so the next launch can clean up.
    public var saved: [String] {
        leftovers.union(live).sorted()
    }
}
