import Foundation

/// One shelved file as it is saved.
public struct ShelfRecord: Codable, Equatable, Sendable {
    public var path: String
    public var isDirectory: Bool
    /// Finds the file after it is renamed or moved. Nil until a check has made one.
    public var bookmark: Data?

    public init(path: String, isDirectory: Bool = false, bookmark: Data? = nil) {
        self.path = path
        self.isDirectory = isDirectory
        self.bookmark = bookmark
    }

    /// The saved shelf. Lilt 1.0.0 saved only `paths`, and going back to it changes only them,
    /// so they decide which files are on the shelf and in what order; `records` add what is known
    /// about each. An entry that is not a full path names no file and is left out.
    public static func saved(paths: [String], records: [ShelfRecord]) -> [ShelfRecord] {
        let known = Dictionary(records.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        return paths.filter { $0.hasPrefix("/") }.map { known[$0] ?? ShelfRecord(path: $0) }
    }
}

/// A file a check found. Its path differs from the one checked when the file was renamed or moved.
public struct ShelfFinding: Equatable, Sendable {
    public var item: ShelfItem
    /// Finds the file from here on. Nil when one could not be made.
    public var bookmark: Data?

    public init(item: ShelfItem, bookmark: Data?) {
        self.item = item
        self.bookmark = bookmark
    }
}

/// What happens to the shelf: user actions, launch, and the outcomes of the file checks the
/// ledger asked for.
public enum ShelfEvent: Equatable, Sendable {
    /// The app launched with these saved files.
    case launch(saved: [ShelfRecord])
    /// Files dropped on the island. The drag source vouches that they exist. Those at the paths `keeping`
    /// stay on the shelf even when it is full.
    case drop([ShelfItem], keeping: Set<String> = [])
    case remove(paths: Set<String>)
    case clear
    /// Puts back what was removed or cleared, while it is offered. Files at the paths `keeping` do not leave to make room.
    case undo(keeping: Set<String> = [])
    /// The time to take back offer `number` is up (`ShelfEffect.expireUndo`).
    case undoExpired(number: Int)
    /// A request to check where shelved files are.
    case revalidate
    /// A check returned: the file at its path or wherever it is now, nil if it was not found.
    case checkReturned(path: String, generation: Int, found: ShelfFinding?)
    /// A check's watchdog fired before the check returned.
    case checkTimedOut(path: String, generation: Int)
}

/// What the app must do after an event.
public enum ShelfEffect: Equatable, Sendable {
    /// Save these files, oldest first.
    case save([ShelfRecord])
    /// Show the shelf activity with this content.
    case publish(ShelfContent)
    /// End the shelf activity: the shelf is empty, with nothing to undo.
    case end
    /// Send `undoExpired` with this number after so many seconds.
    case expireUndo(number: Int, after: TimeInterval)
    /// Find the file of this one path, following `bookmark` when nothing is at the path, in its
    /// own background task, then send `checkReturned` with this generation. Send `checkTimedOut`
    /// if it has not returned after `ShelfLedger.checkTimeout` seconds.
    case check(path: String, bookmark: Data?, generation: Int)
    /// A result for a check the ledger never asked for, or already heard back from.
    case ignored(path: String, generation: Int)
}

/// The shelf as data: its items and every rule about them. File checks run elsewhere, one path
/// per check; the ledger asks for them by generation.
///
/// - Keeping: only the user (or the cap) takes a file off the shelf. A check that finds the file
///   somewhere else moves its entry to the new path and name, in place; if that path is already
///   shelved, the two become the entry that was there. A check that finds nothing marks the entry
///   not available, and a later check that finds the file makes it available again.
/// - In flight: a path has at most one check in flight, whether it is on the shelf, removed,
///   cleared or dropped again meanwhile. The entry ends only when that check returns, so a hung
///   path (a dead network volume) never ties up a second call. A check that outlives
///   `checkTimeout` marks its path unreachable: it stays on the shelf, unchecked, until the
///   check returns. Nothing else is affected.
/// - Confirmation: drops and checks that find the file stamp a path. A result that the file is
///   not there (missing or moved) counts only if the path was not confirmed after that check
///   started.
/// - Admission: at most `maximumChecksInFlight` checks are in flight in total, hung ones
///   included, so distinct hung paths cannot pile up blocked calls. Paths wait in two queues,
///   the launch restore's first, then revalidation's, and start in order as slots free.
///   Revalidation queues each shelved path not already queued or in flight; removing a path,
///   or Clear, takes it out of the queue. While paths wait, files stay as they are.
/// - Order: every file has a place, and the shelf is always in that order. A drop takes the
///   newest places, also for files already on the shelf. Saved files have older places than any
///   drop, in saved order.
/// - Undo: files taken off the shelf are offered back for a few seconds (`UndoOffer`). Files
///   removed one after another in that time are offered together, since a second press on the
///   first one's button can remove its neighbour. Until the offer ends, the ledger remembers their
///   places and what it knew about them, and Undo puts each back at its place, except one the
///   user dropped again meanwhile. What is saved never waits for the offer.
/// - Launch restore: the saved paths are checked one by one; each joins the shelf at its place
///   when its check returns, or times out (not available until it returns). A file dropped
///   meanwhile no longer waits, and a later restore result for it changes nothing. Edits always
///   save. Waiting files share the same places as visible ones, so a pasted file keeps its place
///   even before its check starts. Removing a path, or Clear, takes it out.
public struct ShelfLedger: Sendable {
    public static let checkTimeout: TimeInterval = 2
    public static let maximumChecksInFlight = 4

    public private(set) var shelf = ShelfContent(items: [])
    /// Paths with a check in flight.
    public var checking: Set<String> { Set(flights.keys) }
    /// Paths whose check has outlived `checkTimeout` and not returned.
    public var unreachable: Set<String> { Set(flights.filter(\.value.unreachable).keys) }
    public var isRestoring: Bool { !waiting.isEmpty }

    /// Includes files awaiting restore and files that Undo can still bring back.
    public var retainedPaths: Set<String> { Set(places.keys) }

    private struct Flight: Sendable {
        var generation: Int
        /// The tick when the check started, compared against confirmations.
        var tick: Int
        var startedAt: Date
        var unreachable = false
    }

    private var flights: [String: Flight] = [:]
    /// The tick each shelved path was last confirmed to exist.
    private var confirmedAt: [String: Int] = [:]
    /// How to find each shelved or waiting file once it leaves its path.
    private var bookmarks: [String: Data] = [:]
    /// Saved files the launch restore is still checking. Never on the shelf. Those without a
    /// check in flight are queued for a free slot.
    private var waiting: [ShelfItem] = []
    /// Each shelved or waiting file's place in the order, older files lower.
    private var places: [String: Int] = [:]
    private var newestPlace = 0
    private var undo = UndoOffer<[ShelfItem]>()
    /// Shelved paths waiting for a slot to be checked, in shelf order.
    private var revalidationQueue: [String] = []
    /// Orders confirmations against check starts.
    private var tick = 0
    private var generation = 0
    /// The list last saved, or read at launch: `.save` goes out whenever `savedRecords` differs.
    private var persisted: [ShelfRecord] = []

    public init() {}

    /// Turning the shelf off ends the undo offer and queued work. Checks already under way
    /// still occupy their places until they return, even if the shelf opens again first.
    public mutating func stop() {
        var stopped = ShelfLedger()
        stopped.flights = flights
        stopped.tick = tick
        stopped.generation = generation
        self = stopped
    }

    /// A check still running when the shelf comes back on keeps its original deadline.
    public var pendingTimeouts: [(path: String, generation: Int, deadline: Date)] {
        flights.compactMap { path, flight in
            guard !flight.unreachable else { return nil }
            return (path, flight.generation, flight.startedAt.addingTimeInterval(Self.checkTimeout))
        }
    }

    /// Applies `event`. Saving and publishing are decided here, once for every event: `.save`
    /// whenever `savedRecords` changed, even if the shelf did not; `.publish` or `.end` only when
    /// the shelf changed. An event that changes neither emits only its other work, if any.
    public mutating func reduce(_ event: ShelfEvent, now: Date) -> [ShelfEffect] {
        let shelfBefore = shelf
        if case .launch(let saved) = event { persisted = saved }
        let work = apply(event, now: now)
        settle()
        var effects: [ShelfEffect] = []
        let records = savedRecords
        if records != persisted {
            persisted = records
            effects.append(.save(records))
        }
        if shelf != shelfBefore { effects.append(shelf.isEmpty ? .end : .publish(shelf)) }
        return effects + work
    }

    /// Changes the state for `event` and returns the work to start, or an ignored result.
    private mutating func apply(_ event: ShelfEvent, now: Date) -> [ShelfEffect] {
        switch event {
        case .launch(let saved):
            let records = Dictionary(saved.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
            let paths = ShelfContent.restorablePaths(saved.map(\.path))
            let onShelf = Set(shelf.items.map(\.path))
            let pending = paths.filter { !onShelf.contains($0) }.compactMap { records[$0] }
            guard !pending.isEmpty else { return [] }
            let oldest = (places.values.min() ?? 0) - pending.count
            for (index, record) in pending.enumerated() {
                bookmarks[record.path] = record.bookmark
                places[record.path] = oldest + index
            }
            waiting = pending.map {
                ShelfItem(path: $0.path, name: ($0.path as NSString).lastPathComponent,
                          isDirectory: $0.isDirectory, isAvailable: false)
            }
            for path in unreachable { endRestore(of: path) }
            // A path already in flight is answered by that check; the rest wait for a slot.
            return startQueued(now: now)

        case .drop(let items, let kept):
            guard !items.isEmpty else { return [] }
            // Make room once, before separating the files that still need a check.
            let all = ShelfContent(items: orderedItems).adding(items, keeping: kept)
            let incoming = Set(items.lazy.map(\.path))
            let admitted = Set(all.items.map(\.path))
            waiting.removeAll { !admitted.contains($0.path) || incoming.contains($0.path) }
            let pending = Set(waiting.map(\.path))
            shelf.items = all.items.filter { !pending.contains($0.path) }
            // Even a drop that changes nothing confirms its files exist.
            tick += 1
            for item in shelf.items where incoming.contains(item.path) {
                confirmedAt[item.path] = tick
                newestPlace += 1
                places[item.path] = newestPlace
            }
            return []

        case .remove(let paths):
            return takeOff { paths.contains($0.path) }

        case .clear:
            return takeOff { _ in true }

        case .undo(let kept):
            putBack(undoable, keeping: kept)
            _ = undo.take()
            return []

        case .undoExpired(let number):
            _ = undo.expire(number)
            return []

        case .revalidate:
            // A check past its deadline is unreachable even if its watchdog never fired.
            for (path, flight) in flights where now.timeIntervalSince(flight.startedAt) >= Self.checkTimeout {
                giveUpWaiting(for: path)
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
            giveUpWaiting(for: path)
            return []
        }
    }

    /// Takes files off the shelf and out of the launch restore, and offers them back.
    private mutating func takeOff(_ isTaken: (ShelfItem) -> Bool) -> [ShelfEffect] {
        let taken = (shelf.items + waiting).filter(isTaken)
        guard !taken.isEmpty else { return [] }
        shelf.items.removeAll(where: isTaken)
        waiting.removeAll(where: isTaken)
        let paths = Set(taken.map(\.path))
        revalidationQueue.removeAll(where: paths.contains)
        undo.offer((undo.removed ?? []).filter { !paths.contains($0.path) } + taken)
        return [.expireUndo(number: undo.number, after: undo.duration)]
    }

    /// The files Undo would put back now: those offered that the user has not dropped again.
    private var undoable: [ShelfItem] {
        let onShelf = Set(shelf.items.map(\.path))
        return (undo.removed ?? []).filter { !onShelf.contains($0.path) }
    }

    /// Marks a path whose check is overdue. A restore stops waiting for it.
    private mutating func giveUpWaiting(for path: String) {
        flights[path]?.unreachable = true
        endRestore(of: path)
    }

    /// Applies a returned check of `path` that started at tick `started`.
    private mutating func answer(_ path: String, found: ShelfFinding?, startedAt started: Int) {
        endRestore(of: path)
        guard shelf.items.contains(where: { $0.path == path }),
              found?.item.path == path || confirmedAt[path, default: 0] < started else { return }
        guard let found else {
            update(path) { $0.isAvailable = false }
            return
        }
        let current = found.item.path
        if current != path { move(path, to: current) }
        tick += 1
        confirmedAt[current] = tick
        bookmarks[current] = found.bookmark
        update(current) { $0 = found.item }
    }

    /// Moves the entry at `path` to `current` in place. An entry already at `current` stays where
    /// it is, and the one that moved onto it goes.
    private mutating func move(_ path: String, to current: String) {
        if (shelf.items + waiting).contains(where: { $0.path == current }) {
            shelf.items.removeAll { $0.path == path }
            endRestore(of: current)
            return
        }
        update(path) { $0.path = current }
        places[current] = places[path]
    }

    private mutating func update(_ path: String, _ change: (inout ShelfItem) -> Void) {
        guard let index = shelf.items.firstIndex(where: { $0.path == path }) else { return }
        change(&shelf.items[index])
    }

    /// Starts checks while slots are free: queued restore paths first, then queued shelf paths.
    /// A queued path that left the shelf, or got a check meanwhile, leaves the queue.
    private mutating func startQueued(now: Date) -> [ShelfEffect] {
        var effects = waiting.compactMap { startCheck($0.path, now: now) }
        let onShelf = Set(shelf.items.map(\.path))
        var queued: [String] = []
        for path in revalidationQueue where onShelf.contains(path) && flights[path] == nil {
            if let effect = startCheck(path, now: now) { effects.append(effect) } else { queued.append(path) }
        }
        revalidationQueue = queued
        return effects
    }

    /// Asks for a check of `path` unless one is already in flight or every slot is taken.
    private mutating func startCheck(_ path: String, now: Date) -> ShelfEffect? {
        guard flights[path] == nil, flights.count < Self.maximumChecksInFlight else { return nil }
        tick += 1
        generation += 1
        flights[path] = Flight(generation: generation, tick: tick, startedAt: now)
        return .check(path: path, bookmark: bookmarks[path], generation: generation)
    }

    private func isOlder(_ one: ShelfItem, than other: ShelfItem) -> Bool {
        places[one.path, default: 0] < places[other.path, default: 0]
    }

    /// Puts a saved file the restore was waiting for on the shelf, at its place and as not
    /// available until a check finds it. Does nothing for any other path.
    private mutating func endRestore(of path: String) {
        guard let index = waiting.firstIndex(where: { $0.path == path }) else { return }
        shelf.items = (shelf.items + [waiting.remove(at: index)]).sorted(by: isOlder)
    }

    /// Puts files back at their places. Only the newest that fit stay, and those still waiting for
    /// their checks count too. Those at the paths `kept` do not make room for the others.
    private mutating func putBack(_ items: [ShelfItem], keeping kept: Set<String>) {
        let all = (orderedItems + items).sorted(by: isOlder).map(\.path)
        let staying = all.filter(kept.contains).suffix(ShelfContent.maximumItems)
        let admitted = Set(staying + all.filter { !kept.contains($0) }.suffix(ShelfContent.maximumItems - staying.count))
        shelf.items = (shelf.items + items).filter { admitted.contains($0.path) }.sorted(by: isOlder)
        waiting.removeAll { !admitted.contains($0.path) }
    }

    private var orderedItems: [ShelfItem] { (shelf.items + waiting).sorted(by: isOlder) }

    /// The same files that fit on the shelf, including those still waiting for their checks.
    public var savedRecords: [ShelfRecord] {
        orderedItems.map {
            ShelfRecord(path: $0.path, isDirectory: $0.isDirectory, bookmark: bookmarks[$0.path])
        }
    }

    /// Shows whether there is something to undo, and forgets what was known about files that are gone.
    private mutating func settle() {
        let undoable = undoable
        shelf.removed = undoable.count
        let known = Set((shelf.items + waiting + undoable).map(\.path))
        confirmedAt = confirmedAt.filter { known.contains($0.key) }
        bookmarks = bookmarks.filter { known.contains($0.key) }
        places = places.filter { known.contains($0.key) }
    }
}
