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
    func startTimer(duration: TimeInterval, label: String) -> ActivityID {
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
    private var log: [String] = []
    var onReject: ((String) -> Void)?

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
        do {
            let request = try ExternalActivityRequest.decode(payload)
            let id = try request.activityID()
            switch request.action {
            case .end:
                host?.end(id)
                lastAccepted[id] = nil
            case .upsert:
                // At most 20 updates a second per activity; extra updates would only burn energy.
                let now = Date()
                if let last = lastAccepted[id], now.timeIntervalSince(last) < 0.05 { return }
                let activity = try request.activity(now: now)
                lastAccepted[id] = now
                host?.upsert(activity, alert: request.alert ?? (host?.activity(id) == nil))
            }
        } catch {
            onReject?(String(describing: error))
        }
    }
}
