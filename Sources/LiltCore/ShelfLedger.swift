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
/// - Admission: at most `maximumChecksInFlight` checks are in flight in total, hung ones
///   included, so distinct hung paths cannot pile up blocked calls. Paths wait in two queues,
///   the launch restore's first, then revalidation's, and start in order as slots free.
///   Revalidation queues each shelved path not already queued or in flight; removing a path,
///   or Clear, takes it out of the queue. While paths wait, files stay as they are.
/// - Launch restore: the saved paths are checked one by one; each found item joins the shelf in
///   saved order, under anything dropped meanwhile, so the shelf is always the saved paths
///   still alive in saved order, then this session's drops. A file the user drops is always a
///   session drop, whether or not the restore had put it back: it moves to the newest end and
///   leaves the saved order, and a later restore result for it changes nothing. Edits always save. The saved list
///   is that same order with the saved paths not yet confirmed or rejected in their saved
///   places, capped to the newest `ShelfContent.maximumItems`; so it does not depend on when
///   the restore's checks return. Removing a path, or Clear, rejects it.
public struct ShelfLedger: Sendable {
    public static let checkTimeout: TimeInterval = 2
    public static let maximumChecksInFlight = 4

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
        /// Each saved path's position, oldest first. A path dropped this session leaves it.
        var order: [String: Int]
        /// Saved paths not yet confirmed or rejected, in saved order. Never on the shelf. Those
        /// without a check in flight are queued for a free slot.
        var pending: [String]
    }

    private var flights: [String: Flight] = [:]
    /// The tick each shelved path was last confirmed to exist.
    private var confirmedAt: [String: Int] = [:]
    private var restore: Restore?
    /// Shelved paths the launch restore put back and the user has not dropped since. They keep
    /// their saved place until dropped, even after the restore has finished.
    private var restoredOnShelf: Set<String> = []
    /// Shelved paths waiting for a slot to be checked, in shelf order.
    private var revalidationQueue: [String] = []
    /// Orders confirmations against check starts.
    private var tick = 0
    private var generation = 0
    /// The list last saved, or read at launch: `.save` goes out whenever `savedPaths` differs.
    private var persisted: [String] = []

    public init() {}

    /// Applies `event`. Saving and publishing are decided here, once for every event: `.save`
    /// whenever `savedPaths` changed, even if the shelf did not; `.publish` or `.end` only when
    /// the shelf changed. An event that changes neither emits only its checks, if any.
    public mutating func reduce(_ event: ShelfEvent, now: Date) -> [ShelfEffect] {
        let shelfBefore = shelf
        if case .launch(let saved) = event { persisted = saved }
        let work = apply(event, now: now)
        settle()
        var effects: [ShelfEffect] = []
        let paths = savedPaths
        if paths != persisted {
            persisted = paths
            effects.append(.save(paths))
        }
        if shelf != shelfBefore { effects.append(shelf.items.isEmpty ? .end : .publish(shelf)) }
        return effects + work
    }

    /// Changes the state for `event` and returns the checks to start, or an ignored result.
    private mutating func apply(_ event: ShelfEvent, now: Date) -> [ShelfEffect] {
        switch event {
        case .launch(let saved):
            let paths = ShelfContent.restorablePaths(saved)
            let onShelf = Set(shelf.items.map(\.path))
            let pending = paths.filter { !onShelf.contains($0) }
            guard !pending.isEmpty else { return [] }
            restore = Restore(order: Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }),
                              pending: pending)
            // A path already in flight is answered by that check; the rest wait for a slot.
            return startQueued(now: now)

        case .drop(let items):
            guard !items.isEmpty else { return [] }
            // A restored file dropped again becomes a session drop: taken out here, `adding` puts
            // it back at the newest end with the rest of the drop. A file dropped earlier this
            // session keeps its place.
            let incoming = Set(items.lazy.map(\.path))
            var base = shelf
            base.items.removeAll { restoredOnShelf.contains($0.path) && incoming.contains($0.path) }
            let updated = base.adding(items)
            let onShelf = Set(updated.items.map(\.path))
            let dropped = Set(items.lazy.map(\.path).filter { onShelf.contains($0) })
            // Even a drop that changes nothing confirms its files exist.
            tick += 1
            for path in dropped { confirmedAt[path] = tick }
            // A dropped path is confirmed, so the restore need not wait for it, and it leaves
            // the saved order in the same step: a later restore result for it changes nothing.
            restore?.pending.removeAll { dropped.contains($0) }
            for path in dropped { restore?.order[path] = nil }
            restoredOnShelf.subtract(incoming)
            shelf = updated
            return []

        case .remove(let path):
            restore?.pending.removeAll { $0 == path }
            shelf.items.removeAll { $0.path == path }
            revalidationQueue.removeAll { $0 == path }
            return []

        case .clear:
            restore = nil
            shelf.items.removeAll()
            revalidationQueue.removeAll()
            return []

        case .revalidate:
            // A check past its deadline is unreachable even if its watchdog never fired.
            for (path, flight) in flights where now.timeIntervalSince(flight.startedAt) >= Self.checkTimeout {
                flights[path]?.unreachable = true
            }
            for item in shelf.items where flights[item.path] == nil && !revalidationQueue.contains(item.path) {
                revalidationQueue.append(item.path)
            }
            return startQueued(now: now)

        case .checkReturned(let path, let generation, let found):
            guard let flight = flights[path], flight.generation == generation else {
                return [.ignored(path: path, generation: generation)]
            }
            flights[path] = nil
            answer(path, found: found, startedAt: flight.tick)
            return startQueued(now: now)

        case .checkTimedOut(let path, let generation):
            guard flights[path]?.generation == generation else { return [] }
            flights[path]?.unreachable = true
            return []
        }
    }

    /// Applies a returned check of `path` that started at tick `started`.
    private mutating func answer(_ path: String, found: ShelfItem?, startedAt started: Int) {
        if restore?.pending.contains(path) == true {
            restore?.pending.removeAll { $0 == path }
            guard let found else { return }
            tick += 1
            confirmedAt[path] = tick
            restoredOnShelf.insert(path)
            insertRestored(found)
            return
        }
        guard found == nil, confirmedAt[path, default: 0] < started else { return }
        shelf.items.removeAll { $0.path == path }
    }

    /// Starts checks while slots are free: queued restore paths first, then queued shelf paths.
    /// A queued path that left the shelf, or got a check meanwhile, leaves the queue.
    private mutating func startQueued(now: Date) -> [ShelfEffect] {
        var effects = (restore?.pending ?? []).compactMap { startCheck($0, now: now) }
        let onShelf = Set(shelf.items.map(\.path))
        var waiting: [String] = []
        for path in revalidationQueue where onShelf.contains(path) && flights[path] == nil {
            if let effect = startCheck(path, now: now) { effects.append(effect) } else { waiting.append(path) }
        }
        revalidationQueue = waiting
        return effects
    }

    /// Asks for a check of `path` unless one is already in flight or every slot is taken.
    private mutating func startCheck(_ path: String, now: Date) -> ShelfEffect? {
        guard flights[path] == nil, flights.count < Self.maximumChecksInFlight else { return nil }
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

    /// The paths to save, oldest first: the shelf with the saved paths not yet confirmed or
    /// rejected in their saved places (where they would go on returning), then the newest
    /// `ShelfContent.maximumItems` of them.
    public var savedPaths: [String] {
        var paths = shelf.items.map(\.path)
        for path in restore?.pending ?? [] { paths.insert(path, at: restoredIndex(of: path, in: paths)) }
        return Array(paths.suffix(ShelfContent.maximumItems))
    }

    /// Ends a restore with nothing left pending and forgets bookkeeping for paths off the shelf.
    private mutating func settle() {
        if restore?.pending.isEmpty == true { restore = nil }
        let onShelf = Set(shelf.items.map(\.path))
        confirmedAt = confirmedAt.filter { onShelf.contains($0.key) }
        restoredOnShelf.formIntersection(onShelf)
    }
}
