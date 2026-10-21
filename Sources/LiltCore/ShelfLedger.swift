import Foundation

/// What happens to the shelf: user actions, launch, and the outcomes of the file checks the
/// ledger asked for.
public enum ShelfEvent: Equatable, Sendable {
    /// The app launched with these saved paths.
    case launch(saved: [String])
    /// The launch check of saved paths returned the items whose files exist.
    case restoreReturned(generation: Int, found: [ShelfItem])
    /// Files dropped on the island. The drag source vouches that they exist.
    case drop([ShelfItem])
    case remove(path: String)
    case clear
    /// A request to check that shelved files still exist.
    case revalidate
    /// A check returned the paths whose files exist.
    case checkReturned(generation: Int, present: Set<String>)
    /// A check's watchdog fired before the check returned.
    case checkTimedOut(generation: Int)
}

/// A check whose result the ledger threw away.
public enum ShelfResult: Equatable, Sendable {
    case restore(generation: Int)
    case check(generation: Int)
}

/// What the app must do after an event.
public enum ShelfEffect: Equatable, Sendable {
    /// Save these paths, oldest first.
    case save([String])
    /// Show the shelf activity with this content.
    case publish(ShelfContent)
    /// End the shelf activity: the shelf is empty.
    case end
    /// Check which of these saved paths exist, then send `restoreReturned` with this generation.
    case restore(paths: [String], generation: Int)
    /// Check which of these paths exist, then send `checkReturned` with this generation. Send
    /// `checkTimedOut` if it has not returned after `ShelfLedger.checkTimeout` seconds.
    case check(paths: [String], generation: Int)
    /// A result arrived too late to matter and changed nothing.
    case ignored(ShelfResult)
}

/// The shelf as data: its items and every rule about them. File checks run elsewhere; the
/// ledger asks for them by generation, so a result that arrives after the state it was asked
/// for has moved on can never undo something newer.
///
/// - A launch restore defers saving until it returns, and its found items go under anything
///   dropped meanwhile. Files removed meanwhile, by hand or by a check, stay removed. Clear
///   abandons the restore: changes save at once and its result is ignored.
/// - At most one live check runs, and at most two are outstanding. A check that has not
///   returned in `checkTimeout` is stale: its result is ignored and its paths are quarantined,
///   so later checks skip them (and still cover everything else) until a check of them returns
///   or they leave the shelf.
/// - A check removes only files it found missing that were not dropped again after it started.
public struct ShelfLedger: Sendable {
    public static let checkTimeout: TimeInterval = 5
    public static let maximumOutstandingChecks = 2

    public private(set) var shelf = ShelfContent(items: [])
    /// Bumped by every change and every accepted drop.
    public private(set) var revision = 0
    /// Paths a hung check was holding, with that check's generation.
    public private(set) var quarantined: [String: Int] = [:]
    public var isRestoring: Bool { restore != nil }
    /// Checks that have not returned, stale ones included.
    public var outstandingChecks: Int { checks.count }

    private struct Restore: Sendable {
        var generation: Int
        /// Paths removed while the restore ran; they must not come back with its result.
        var removed: Set<String> = []
    }

    private struct Check: Sendable {
        var paths: [String]
        var revision: Int
        var startedAt: Date
        var stale = false
    }

    private var restore: Restore?
    private var restoreGeneration = 0
    private var checks: [Int: Check] = [:]
    private var checkGeneration = 0
    /// The revision of the latest drop of each shelved path. A check that started at or after it
    /// may remove the path; an older one may not.
    private var droppedAt: [String: Int] = [:]

    public init() {}

    public mutating func reduce(_ event: ShelfEvent, now: Date) -> [ShelfEffect] {
        switch event {
        case .launch(let saved):
            let paths = ShelfContent.restorablePaths(saved)
            guard !paths.isEmpty else { return [] }
            restoreGeneration += 1
            restore = Restore(generation: restoreGeneration)
            return [.restore(paths: paths, generation: restoreGeneration)]

        case .restoreReturned(let generation, let found):
            guard let current = restore, current.generation == generation else {
                return [.ignored(.restore(generation: generation))]
            }
            restore = nil
            // Anything dropped while the check ran is newer than what was saved.
            shelf = ShelfContent(items: found.filter { !current.removed.contains($0.path) }).adding(shelf.items)
            return changed()

        case .drop(let items):
            guard !items.isEmpty else { return [] }
            // Even a drop that changes nothing confirms its files exist; an older check must not
            // remove them.
            revision += 1
            let updated = shelf.adding(items)
            let kept = Set(updated.items.map(\.path))
            for item in items where kept.contains(item.path) { droppedAt[item.path] = revision }
            restore?.removed.subtract(items.lazy.map(\.path))
            guard updated != shelf else { return [] }
            shelf = updated
            return changed()

        case .remove(let path):
            restore?.removed.insert(path)
            guard shelf.items.contains(where: { $0.path == path }) else { return [] }
            shelf.items.removeAll { $0.path == path }
            return changed()

        case .clear:
            // Abandon a restore in flight: from now on changes save at once.
            restore = nil
            shelf.items.removeAll()
            return changed()

        case .revalidate:
            // A live check past its deadline is stale even if its watchdog never fired.
            if let (generation, check) = live, now.timeIntervalSince(check.startedAt) >= Self.checkTimeout {
                markStale(generation)
            }
            guard live == nil, checks.count < Self.maximumOutstandingChecks else { return [] }
            let paths = shelf.items.map(\.path).filter { quarantined[$0] == nil }
            guard !paths.isEmpty else { return [] }
            checkGeneration += 1
            checks[checkGeneration] = Check(paths: paths, revision: revision, startedAt: now)
            return [.check(paths: paths, generation: checkGeneration)]

        case .checkReturned(let generation, let present):
            guard let check = checks.removeValue(forKey: generation) else {
                return [.ignored(.check(generation: generation))]
            }
            // The file system answered for these paths, so later checks may include them again.
            for path in check.paths where quarantined[path].map({ $0 <= generation }) == true {
                quarantined[path] = nil
            }
            guard !check.stale else { return [.ignored(.check(generation: generation))] }
            let missing = Set(check.paths).subtracting(present).filter { droppedAt[$0, default: 0] <= check.revision }
            guard shelf.items.contains(where: { missing.contains($0.path) }) else { return [] }
            restore?.removed.formUnion(missing)
            shelf.items.removeAll { missing.contains($0.path) }
            return changed()

        case .checkTimedOut(let generation):
            guard checks[generation]?.stale == false else { return [] }
            markStale(generation)
            return []
        }
    }

    private var live: (Int, Check)? {
        checks.first { !$0.value.stale }.map { ($0.key, $0.value) }
    }

    /// Ignores the check's result and keeps later checks away from the paths it is stuck on.
    private mutating func markStale(_ generation: Int) {
        guard let check = checks[generation] else { return }
        checks[generation]?.stale = true
        let onShelf = Set(shelf.items.map(\.path))
        for path in check.paths where onShelf.contains(path) { quarantined[path] = generation }
    }

    private mutating func changed() -> [ShelfEffect] {
        revision += 1
        let onShelf = Set(shelf.items.map(\.path))
        droppedAt = droppedAt.filter { onShelf.contains($0.key) }
        quarantined = quarantined.filter { onShelf.contains($0.key) }
        var effects: [ShelfEffect] = []
        // While saved paths are being checked on launch the merged list is saved when it returns.
        if restore == nil { effects.append(.save(shelf.items.map(\.path))) }
        effects.append(shelf.items.isEmpty ? .end : .publish(shelf))
        return effects
    }
}
