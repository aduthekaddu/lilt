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

/// Files dropped on the island, kept as paths until dragged out or cleared, and remembered
/// across launches.
@MainActor
final class ShelfSource: ActivitySource {
    private var host: ActivityHost?
    private(set) var items: [ShelfItem] = []
    private let defaults: UserDefaults
    static let maximumItems = 50
    private static let key = "shelfPaths"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start(_ host: ActivityHost) {
        self.host = host
        let saved = defaults.stringArray(forKey: Self.key) ?? []
        items = saved.compactMap { Self.item(for: URL(fileURLWithPath: $0)) }
        publish(save: false)
    }

    func stop() {}

    /// Adds files not already on the shelf. Returns how many were added.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        var added = 0
        for url in urls where url.isFileURL {
            guard !items.contains(where: { $0.path == url.path }), let item = Self.item(for: url) else { continue }
            items.append(item)
            added += 1
        }
        if items.count > Self.maximumItems { items.removeFirst(items.count - Self.maximumItems) }
        if added > 0 { publish() }
        return added
    }

    func remove(_ path: String) {
        items.removeAll { $0.path == path }
        publish()
    }

    func clear() {
        items.removeAll()
        publish()
    }

    private static func item(for url: URL) -> ShelfItem? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        return ShelfItem(path: url.path, name: url.lastPathComponent, isDirectory: isDirectory.boolValue)
    }

    private func publish(save: Bool = true) {
        if save { defaults.set(items.map(\.path), forKey: Self.key) }
        if items.isEmpty {
            host?.end(IslandModel.shelfID)
        } else {
            host?.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                                  content: .shelf(ShelfContent(items: items)), startedAt: Date()), alert: false)
        }
    }
}
