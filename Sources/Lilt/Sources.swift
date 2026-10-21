import AppKit
import LiltCore

/// Something that feeds activities or HUDs into the island.
@MainActor
protocol ActivitySource: AnyObject {
    func start(_ host: ActivityHost)
    func stop()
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
        if let paused = timer.pausedRemaining {
            timer.endsAt = Date().addingTimeInterval(paused)
            timer.pausedRemaining = nil
        } else {
            timer.pausedRemaining = timer.remaining(at: Date())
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
        guard var timer = timers[id] else { return }
        timer.isFinished = true
        timers[id] = timer
        finishWork[id] = nil
        publish(id, alert: true)
        NSSound(named: "Glass")?.play()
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

/// Files dropped on the island, kept across launches. A drop does no file system work (the
/// drag source vouches for its files); existence checks run off the main thread on launch and
/// every few seconds while the shelf is open.
@MainActor
final class ShelfSource: ActivitySource {
    private var host: ActivityHost?
    private(set) var shelf = ShelfContent(items: [])
    private let defaults: UserDefaults
    private static let key = "shelfPaths"
    private var stopped = false

    /// While saved paths are being checked on launch, changes are not saved: the merged list is.
    /// Clear abandons the restore: `restoreGeneration` moves on, so its result is ignored.
    private var restoring = false
    private var restoreGeneration = 0
    private var removedWhileRestoring = Set<String>()

    /// Bumped by every change and every accepted drop, so a check that started before one is
    /// not applied after it.
    private var revision = 0
    /// The generation of the check that is running and has not timed out, if any.
    private var liveCheck: Int?
    private var checkGeneration = 0
    /// Checks that have not returned yet, stale ones included. A hung file system call never
    /// returns, so this is capped at two: one stale and one live.
    private var outstandingChecks = 0
    private static let checkTimeout: Duration = .seconds(5)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start(_ host: ActivityHost) {
        self.host = host
        stopped = false
        let paths = ShelfContent.restorablePaths(defaults.stringArray(forKey: Self.key) ?? [])
        guard !paths.isEmpty else { return }
        restoring = true
        restoreGeneration += 1
        let generation = restoreGeneration
        Task { [weak self] in
            let found = await Self.existing(paths)
            // A Clear since the restore began abandoned it, and has been saving ever since.
            guard let self, self.restoreGeneration == generation else { return }
            let skip = self.stopped
            let removed = self.removedWhileRestoring
            self.restoring = false
            self.removedWhileRestoring.removeAll()
            guard !skip else {
                // Changes made while restoring were not saved; save what the shelf holds now.
                self.defaults.set(self.shelf.items.map(\.path), forKey: Self.key)
                return
            }
            // Anything dropped while the check ran is newer than what was saved.
            self.shelf = ShelfContent(items: found.filter { !removed.contains($0.path) }).adding(self.shelf.items)
            self.changed()
        }
    }

    func stop() {
        stopped = true
    }

    /// Keeps dropped files. Returns whether there was a file to keep. Only the last few hundred
    /// files of a drop are looked at, and only items that can still make the shelf are built.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        let incoming = urls.suffix(4 * ShelfContent.maximumItems).lazy.filter(\.isFileURL).map {
            ShelfItem(path: $0.path, name: $0.lastPathComponent, isDirectory: $0.hasDirectoryPath)
        }
        guard !incoming.isEmpty else { return false }
        // Even a drop that changes nothing confirms its files exist; an older check must not win.
        revision += 1
        let updated = shelf.adding(incoming)
        if updated != shelf {
            shelf = updated
            changed()
        }
        return true
    }

    func remove(_ path: String) {
        if restoring { removedWhileRestoring.insert(path) }
        shelf.items.removeAll { $0.path == path }
        changed()
    }

    func clear() {
        // Abandon a restore in flight: from now on changes save at once.
        restoring = false
        restoreGeneration += 1
        removedWhileRestoring.removeAll()
        shelf.items.removeAll()
        changed(saveNow: true)
    }

    /// Forgets files that were moved or deleted since they were shelved. One live check runs at
    /// a time; a check that runs into a change is thrown away and run again. A check that has
    /// not returned in 5 s is stale: its result is ignored and a new one may start, but never
    /// with two checks outstanding.
    func revalidate() {
        guard liveCheck == nil, outstandingChecks < 2, !shelf.items.isEmpty else { return }
        checkGeneration += 1
        let generation = checkGeneration
        liveCheck = generation
        outstandingChecks += 1
        let paths = shelf.items.map(\.path)
        let revisionAtStart = revision
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.checkTimeout)
            guard !Task.isCancelled, let self, self.liveCheck == generation else { return }
            self.liveCheck = nil
        }
        Task { [weak self] in
            let present = Set(await Self.existing(paths).map(\.path))
            watchdog.cancel()
            guard let self else { return }
            self.outstandingChecks -= 1
            guard self.liveCheck == generation else { return }
            self.liveCheck = nil
            guard self.revision == revisionAtStart else {
                self.revalidate()
                return
            }
            let missing = Set(paths).subtracting(present)
            guard !missing.isEmpty else { return }
            self.shelf.items.removeAll { missing.contains($0.path) }
            self.changed()
        }
    }

    /// The items whose files still exist, checked on a background thread.
    nonisolated private static func existing(_ paths: [String]) async -> [ShelfItem] {
        await Task.detached(priority: .utility) {
            paths.compactMap { path -> ShelfItem? in
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
                return ShelfItem(path: path, name: (path as NSString).lastPathComponent, isDirectory: isDirectory.boolValue)
            }
        }.value
    }

    private func changed(saveNow: Bool = false) {
        revision += 1
        if saveNow || !restoring { defaults.set(shelf.items.map(\.path), forKey: Self.key) }
        guard !stopped else { return }
        if shelf.items.isEmpty {
            host?.end(IslandModel.shelfID)
        } else {
            host?.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                                  content: .shelf(shelf), startedAt: Date()), alert: false)
        }
    }
}
