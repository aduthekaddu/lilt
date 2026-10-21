import Foundation

/// What happens to the shelf: user actions, launch, and the outcomes of the file checks the
/// ledger asked for.
public enum ShelfEvent: Equatable, Sendable {
    /// The app launched with these saved paths.
    case launch(saved: [String])
    /// Files dropped on the island. The drag source vouches that they exist.
    case drop([ShelfItem])
    case remove(path: String)
    case clear
    /// A request to check that shelved files still exist.
    case revalidate
    /// A check returned: the file's item if it exists, nil if it does not.
    case checkReturned(path: String, generation: Int, found: ShelfItem?)
    /// A check's watchdog fired before the check returned.
    case checkTimedOut(path: String, generation: Int)
}

/// What the app must do after an event.
public enum ShelfEffect: Equatable, Sendable {
    /// Save these paths, oldest first.
    case save([String])
    /// Show the shelf activity with this content.
    case publish(ShelfContent)
    /// End the shelf activity: the shelf is empty.
    case end
    /// Check whether this one path exists, in its own background task, then send
    /// `checkReturned` with this generation. Send `checkTimedOut` if it has not returned after
    /// `ShelfLedger.checkTimeout` seconds.
    case check(path: String, generation: Int)
    /// A result for a check the ledger never asked for, or already heard back from.
    case ignored(path: String, generation: Int)
}

/// The shelf as data: its items and every rule about them. File checks run elsewhere, one path
/// per check; the ledger asks for them by generation.
///
/// - In flight: a path has at most one check in flight, whether it is on the shelf, removed,
///   cleared or dropped again meanwhile. The entry ends only when that check returns, so a hung
///   path (a dead network volume) never ties up a second call. A check that outlives
///   `checkTimeout` marks its path unreachable: it stays on the shelf, unchecked, until the
///   check returns. Nothing else is affected.
/// - Confirmation: drops and the launch restore's findings stamp a path. A "missing" result
///   removes the path only if it was not confirmed after that check started.
/// - Launch restore: the saved paths are checked one by one; each found item joins the shelf in
///   saved order, under anything dropped meanwhile. Edits always save. While the restore is
///   pending, the saved list is the shelf plus the saved paths it has not yet confirmed or
///   rejected; removing a path, or Clear, rejects it.
public struct ShelfLedger: Sendable {
    public static let checkTimeout: TimeInterval = 2

    public private(set) var shelf = ShelfContent(items: [])
    /// Paths with a check in flight.
    public var checking: Set<String> { Set(flights.keys) }
    /// Paths whose check has outlived `checkTimeout` and not returned.
    public var unreachable: Set<String> { Set(flights.filter(\.value.unreachable).keys) }
    public var isRestoring: Bool { restore != nil }

    private struct Flight: Sendable {
        var generation: Int
        /// The tick when the check started, compared against confirmations.
        var tick: Int
        var startedAt: Date
        var unreachable = false
    }

    private struct Restore: Sendable {
        /// Each saved path's position, oldest first.
        var order: [String: Int]
        /// Saved paths not yet confirmed or rejected, in saved order. Never on the shelf.
        var pending: [String]
    }

    private var flights: [String: Flight] = [:]
    /// The tick each shelved path was last confirmed to exist.
    private var confirmedAt: [String: Int] = [:]
    private var restore: Restore?
    /// Orders confirmations against check starts.
    private var tick = 0
    private var generation = 0

    public init() {}

    public mutating func reduce(_ event: ShelfEvent, now: Date) -> [ShelfEffect] {
        switch event {
        case .launch(let saved):
            let paths = ShelfContent.restorablePaths(saved)
            let onShelf = Set(shelf.items.map(\.path))
            let pending = paths.filter { !onShelf.contains($0) }
            guard !pending.isEmpty else { return [] }
            restore = Restore(order: Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }),
                              pending: pending)
            // A path already in flight is answered by that check.
            return pending.compactMap { startCheck($0, now: now) }

        case .drop(let items):
            guard !items.isEmpty else { return [] }
            let updated = shelf.adding(items)
            let kept = Set(updated.items.map(\.path))
            // Even a drop that changes nothing confirms its files exist.
            tick += 1
            for item in items where kept.contains(item.path) { confirmedAt[item.path] = tick }
            // A dropped path is confirmed; the restore need not wait for it.
            restore?.pending.removeAll { kept.contains($0) }
            guard updated != shelf else { return [] }
            shelf = updated
            return changed()

        case .remove(let path):
            let wasPending = restore?.pending.contains(path) == true
            restore?.pending.removeAll { $0 == path }
            let wasShelved = shelf.items.contains { $0.path == path }
            guard wasShelved || wasPending else { return [] }
            shelf.items.removeAll { $0.path == path }
            return changed(publish: wasShelved)

        case .clear:
            restore = nil
            shelf.items.removeAll()
            return changed()

        case .revalidate:
            // A check past its deadline is unreachable even if its watchdog never fired.
            for (path, flight) in flights where now.timeIntervalSince(flight.startedAt) >= Self.checkTimeout {
                flights[path]?.unreachable = true
            }
            return shelf.items.compactMap { startCheck($0.path, now: now) }

        case .checkReturned(let path, let generation, let found):
            guard let flight = flights[path], flight.generation == generation else {
                return [.ignored(path: path, generation: generation)]
            }
            flights[path] = nil
            if restore?.pending.contains(path) == true {
                restore?.pending.removeAll { $0 == path }
                guard let found else { return changed(publish: false) }
                tick += 1
                confirmedAt[path] = tick
                insertRestored(found)
                return changed()
            }
            guard found == nil, shelf.items.contains(where: { $0.path == path }),
                  confirmedAt[path, default: 0] < flight.tick else { return [] }
            shelf.items.removeAll { $0.path == path }
            return changed()

        case .checkTimedOut(let path, let generation):
            guard flights[path]?.generation == generation else { return [] }
            flights[path]?.unreachable = true
            return []
        }
    }

    /// Asks for a check of `path` unless one is already in flight.
    private mutating func startCheck(_ path: String, now: Date) -> ShelfEffect? {
        guard flights[path] == nil else { return nil }
        tick += 1
        generation += 1
        flights[path] = Flight(generation: generation, tick: tick, startedAt: now)
        return .check(path: path, generation: generation)
    }

    /// Where a saved path goes among `paths`: after saved paths older than it, before newer
    /// saved paths and anything dropped since launch.
    private func restoredIndex(of path: String, in paths: [String]) -> Int {
        guard let order = restore?.order, let index = order[path] else { return paths.count }
        return paths.firstIndex { order[$0].map { $0 > index } ?? true } ?? paths.count
    }

    private mutating func insertRestored(_ item: ShelfItem) {
        shelf.items.insert(item, at: restoredIndex(of: item.path, in: shelf.items.map(\.path)))
        let overflow = shelf.items.count - ShelfContent.maximumItems
        if overflow > 0 { shelf.items.removeFirst(overflow) }
    }

    /// The paths to save: the shelf, plus while restoring the saved paths not yet confirmed or
    /// rejected, in saved order.
    public var savedPaths: [String] {
        var paths = shelf.items.map(\.path)
        for path in restore?.pending ?? [] { paths.insert(path, at: restoredIndex(of: path, in: paths)) }
        return paths
    }

    private mutating func changed(publish: Bool = true) -> [ShelfEffect] {
        if restore?.pending.isEmpty == true { restore = nil }
        let onShelf = Set(shelf.items.map(\.path))
        confirmedAt = confirmedAt.filter { onShelf.contains($0.key) }
        var effects: [ShelfEffect] = [.save(savedPaths)]
        if publish { effects.append(shelf.items.isEmpty ? .end : .publish(shelf)) }
        return effects
    }
}
