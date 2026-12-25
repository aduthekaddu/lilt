import AppKit
import LiltCore

/// Something that feeds activities or HUDs into the island.
@MainActor
protocol ActivitySource: AnyObject {
    func start(_ host: ActivityHost)
    func stop()
}

/// A source whose activities offer actions. The app hands it presses on its own activities
/// only, after checking that the activity still offers the action (`ActivityActionRouting`).
@MainActor
protocol ActionHandling: AnyObject {
    func perform(_ action: String, on id: ActivityID)
    /// The user closed the activity from the open island.
    func dismiss(_ id: ActivityID)
}

/// The narrow surface a source may use. Sources never touch the model directly.
@MainActor
final class ActivityHost {
    private let controller: IslandController

    init(controller: IslandController) {
        self.controller = controller
    }

    func upsert(_ activity: Activity, alert: Bool = false) {
        controller.send(.upsert(activity, alert: alert))
    }

    func end(_ id: ActivityID) {
        controller.send(.end(id))
    }

    func hud(_ state: HUDState) {
        controller.send(.hud(state))
    }

    func suppress(_ reason: Suppression, _ on: Bool) {
        controller.send(.suppress(reason, on))
    }

    func activity(_ id: ActivityID) -> Activity? {
        controller.model.activities[id]
    }
}

/// Countdown timers started from the island or the CLI. Each timer is one activity; the
/// only scheduled work is a single wake-up at the moment it finishes.
@MainActor
final class TimerSource: ActivitySource {
    private var host: ActivityHost?
    private var timers: [ActivityID: TimerContent] = [:]
    private var finishWork: [ActivityID: DispatchWorkItem] = [:]
    private var counter = 0
    /// Plays a chime when a timer finishes (a setting).
    var playsSound = true

    func start(_ host: ActivityHost) {
        self.host = host
    }

    func stop() {
        finishWork.values.forEach { $0.cancel() }
        finishWork.removeAll()
        for id in timers.keys { host?.end(id) }
        timers.removeAll()
    }

    @discardableResult
    func startTimer(duration: TimeInterval, label: String) -> ActivityID? {
        guard timers.count < Self.maximumTimers else { return nil }
        counter += 1
        let id = ActivityID("timer.\(counter)")
        let content = TimerContent(label: label, duration: duration, endsAt: Date().addingTimeInterval(duration))
        timers[id] = content
        publish(id, alert: true)
        scheduleFinish(id)
        return id
    }

    func toggle(_ id: ActivityID) {
        guard var timer = timers[id], !timer.isFinished else { return }
        let now = Date()
        if let paused = timer.pausedRemaining {
            timer.endsAt = now.addingTimeInterval(paused)
            timer.pausedRemaining = nil
        } else {
            let remaining = timer.remaining(at: now)
            // At or past the deadline, before the queued finish work has run: the timer is
            // done. Pausing would store zero and cancel the only finish, so it would never alert.
            guard remaining > 0 else {
                finish(id)
                return
            }
            timer.pausedRemaining = remaining
        }
        timers[id] = timer
        publish(id)
        scheduleFinish(id)
    }

    func extend(_ id: ActivityID, by seconds: TimeInterval) {
        guard var timer = timers[id], !timer.isFinished else { return }
        if let paused = timer.pausedRemaining {
            timer.pausedRemaining = paused + seconds
        } else {
            timer.endsAt = timer.endsAt.addingTimeInterval(seconds)
        }
        timer.duration += seconds
        timers[id] = timer
        publish(id)
        scheduleFinish(id)
    }

    func cancel(_ id: ActivityID) {
        finishWork.removeValue(forKey: id)?.cancel()
        guard timers.removeValue(forKey: id) != nil else { return }
        host?.end(id)
    }

    func owns(_ id: ActivityID) -> Bool { timers[id] != nil }

    static let maximumTimers = 8
    var count: Int { timers.count }

    private func publish(_ id: ActivityID, alert: Bool = false) {
        guard let timer = timers[id] else { return }
        let activity = Activity(id: id, source: "timer", priority: timer.isFinished ? .urgent : .active,
                                content: .timer(timer), startedAt: Date(),
                                expiresAt: timer.isFinished ? Date().addingTimeInterval(45) : nil)
        host?.upsert(activity, alert: alert)
    }

    private func scheduleFinish(_ id: ActivityID) {
        finishWork.removeValue(forKey: id)?.cancel()
        guard let timer = timers[id], timer.pausedRemaining == nil, !timer.isFinished else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.finish(id) }
        }
        finishWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, timer.endsAt.timeIntervalSinceNow), execute: work)
    }

    private func finish(_ id: ActivityID) {
        guard var timer = timers[id], !timer.isFinished else { return }
        timer.isFinished = true
        timers[id] = timer
        finishWork.removeValue(forKey: id)?.cancel()
        publish(id, alert: true)
        if playsSound { NSSound(named: "Glass")?.play() }
        // The finished timer expires on its own; forget it once the island drops it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 46) { [weak self] in
            MainActor.assumeIsolated {
                if self?.timers[id]?.isFinished == true { self?.timers[id] = nil }
            }
        }
    }
}

/// Live activities from other processes, delivered as distributed notifications carrying a
/// JSON `ExternalActivityRequest`. Every request is validated and rate-limited here.
@MainActor
final class ExternalActivityReceiver: NSObject, ActivitySource {
    private var host: ActivityHost?
    private var lastAccepted: [ActivityID: Date] = [:]
    private var live: Set<ActivityID> = []
    private var budget = TokenBucket(capacity: 40, refillPerSecond: 20)
    var onReject: ((String) -> Void)?
    static let maximumLive = 16

    func start(_ host: ActivityHost) {
        self.host = host
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)),
            name: Notification.Name(ExternalActivityRequest.notificationName), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func received(_ notification: Notification) {
        guard notification.isForThisProcess else { return }
        guard let payload = notification.userInfo?[ExternalActivityRequest.payloadKey] as? String else {
            onReject?("missing payload")
            return
        }
        handle(payload)
    }

    func handle(_ payload: String) {
        let now = Date()
        // A global budget before any parsing: a flood from one process costs a few comparisons.
        guard budget.take(now: now) else {
            onReject?("rate limited")
            return
        }
        do {
            let request = try ExternalActivityRequest.decode(payload)
            let id = try request.activityID()
            live = live.filter { host?.activity($0) != nil }
            lastAccepted = lastAccepted.filter { now.timeIntervalSince($0.value) < 1 }
            switch request.action {
            case .end:
                host?.end(id)
                live.remove(id)
            case .upsert:
                // At most 20 updates a second per activity; extra updates would only burn energy.
                if let last = lastAccepted[id], now.timeIntervalSince(last) < 0.05 { return }
                guard live.contains(id) || live.count < Self.maximumLive else {
                    onReject?("too many live external activities")
                    return
                }
                let activity = try request.activity(now: now)
                lastAccepted[id] = now
                live.insert(id)
                host?.upsert(activity, alert: request.alert ?? (host?.activity(id) == nil))
            }
        } catch {
            onReject?(String(describing: error))
        }
    }
}

/// Allows short bursts but bounds the sustained rate.
struct TokenBucket {
    let capacity: Double
    let refillPerSecond: Double
    private var tokens: Double
    private var last: Date?

    init(capacity: Double, refillPerSecond: Double) {
        self.capacity = capacity
        self.refillPerSecond = refillPerSecond
        tokens = capacity
    }

    mutating func take(now: Date) -> Bool {
        if let last { tokens = min(capacity, tokens + now.timeIntervalSince(last) * refillPerSecond) }
        last = now
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}

/// Files dropped on the island, kept across launches. A thin adapter around `ShelfLedger`,
/// which holds every rule: this class saves to UserDefaults, runs the per-path file checks the
/// ledger asks for off the main thread, times them out, and publishes the shelf. A drop does no file
/// system work on the main thread (the drag source vouches for its files); checks run on launch,
/// after a drop and every few seconds while the shelf is open.
@MainActor
final class ShelfSource: ActivitySource {
    private var host: ActivityHost?
    private var ledger = ShelfLedger()
    var shelf: ShelfContent { ledger.shelf }
    private let defaults: UserDefaults
    /// The shelf's paths, oldest first: all that Lilt 1.0.0 reads and writes.
    private static let pathsKey = "shelfPaths"
    /// What else is known about those files (`ShelfRecord`), as a property list.
    private static let recordsKey = "shelfRecords"
    private var stopped = false
    private var watchdogs: [Int: Task<Void, Never>] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start(_ host: ActivityHost) {
        self.host = host
        stopped = false
        let records = defaults.data(forKey: Self.recordsKey).flatMap { try? PropertyListDecoder().decode([ShelfRecord].self, from: $0) }
        send(.launch(saved: ShelfRecord.saved(paths: defaults.stringArray(forKey: Self.pathsKey) ?? [], records: records ?? [])))
    }

    func stop() {
        stopped = true
    }

    /// Keeps dropped files. Returns whether there was a file to keep. Only the last few hundred
    /// files of a drop are looked at.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        let items = urls.suffix(4 * ShelfContent.maximumItems).filter(\.isFileURL).map {
            ShelfItem(path: $0.path, name: $0.lastPathComponent, isDirectory: $0.hasDirectoryPath)
        }
        guard !items.isEmpty else { return false }
        send(.drop(items))
        // Each new file gets its bookmark now, so it can be followed even if it is renamed before
        // the shelf is opened.
        revalidate()
        return true
    }

    func remove(_ path: String) {
        send(.remove(path: path))
    }

    func clear() {
        send(.clear)
    }

    /// Follows files that were renamed or moved since they were shelved, and marks those that
    /// cannot be found.
    func revalidate() {
        send(.revalidate)
    }

    private func send(_ event: ShelfEvent) {
        for effect in ledger.reduce(event, now: Date()) { perform(effect) }
    }

    private func perform(_ effect: ShelfEffect) {
        switch effect {
        case .save(let records):
            defaults.set(records.map(\.path), forKey: Self.pathsKey)
            defaults.set(try? PropertyListEncoder().encode(records), forKey: Self.recordsKey)
        case .publish(let content):
            guard !stopped else { return }
            host?.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                                  content: .shelf(content), startedAt: Date()), alert: false)
        case .end:
            guard !stopped else { return }
            host?.end(IslandModel.shelfID)
        case .check(let path, let bookmark, let generation):
            // A hung file system call (a dead network volume) never returns; the watchdog lets
            // the ledger mark the path unreachable without waiting for it.
            watchdogs[generation] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ShelfLedger.checkTimeout))
                guard !Task.isCancelled, let self else { return }
                self.watchdogs[generation] = nil
                self.send(.checkTimedOut(path: path, generation: generation))
            }
            Task { [weak self] in
                let found = await ShelfFinder.find(path, bookmark: bookmark)
                guard let self else { return }
                self.watchdogs.removeValue(forKey: generation)?.cancel()
                self.send(.checkReturned(path: path, generation: generation, found: found))
            }
        case .ignored:
            break
        }
    }
}

/// Finds a shelved file on disk.
private enum ShelfFinder {
    /// The file at `path`, or the one `bookmark` leads to when nothing is there. Runs on a Dispatch
    /// queue rather than the Swift concurrency pool, so checks stuck on hung paths (at most
    /// `ShelfLedger.maximumChecksInFlight`) cannot starve the pool's few threads.
    static func find(_ path: String, bookmark: Data?) async -> ShelfFinding? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: locate(path, bookmark: bookmark))
            }
        }
    }

    private static func locate(_ path: String, bookmark: Data?) -> ShelfFinding? {
        // Never asks the user anything and never mounts a volume.
        var isStale = false
        let followed = bookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale).path
        }
        var found = item(at: path)
        // A file at the shelved path is the shelved file, even if it is not the one the bookmark
        // was made for: many apps save by putting a new file in the old one's place. Where names
        // ignore case, a rename that changes only the case leaves the old path working, so that one
        // is followed too. Where they do not, the two paths can be two files.
        if let followed, followed != path, !ShelfFile.isInTrash(followed),
           found == nil || (followed.caseInsensitiveCompare(path) == .orderedSame && isOneFile(followed, path)) {
            found = item(at: followed)
        }
        guard let item = found else { return nil }
        if followed != nil, !isStale, item.path == path { return ShelfFinding(item: item, bookmark: bookmark) }
        // Lilt is not sandboxed, so the bookmark needs no security scope.
        let url = URL(fileURLWithPath: item.path, isDirectory: item.isDirectory)
        return ShelfFinding(item: item, bookmark: (try? url.bookmarkData(options: .withoutImplicitSecurityScope)) ?? bookmark)
    }

    private static func isOneFile(_ first: String, _ second: String) -> Bool {
        var a = stat(), b = stat()
        return stat(first, &a) == 0 && stat(second, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    private static func item(at path: String) -> ShelfItem? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        return ShelfItem(path: path, name: (path as NSString).lastPathComponent, isDirectory: isDirectory.boolValue)
    }
}
