import AppKit
import Foundation
import IOKit.pwr_mgt
import LiltCore

/// Native macOS Stay Awake controller backed by `IOPMAssertionCreateWithName` and `KeepAwakeLedger`.
///
/// Holds a `PreventUserIdleDisplaySleep` power assertion only while active, schedules at most one
/// strict wall-clock timer for timed sessions, and always releases the assertion on stop or app exit.
/// macOS itself lets go of a timed one, should Lilt hang.
@MainActor
final class KeepAwakeSource: ActivitySource, ActionHandling {
    private var host: ActivityHost?
    private var ledger = KeepAwakeLedger()
    private var assertionID: IOPMAssertionID?
    private var wakeUp: DispatchSourceTimer?
    private var clockObserver: NSObjectProtocol?
    private let acquireAssertion: (TimeInterval?) -> IOPMAssertionID?
    private let releaseAssertion: (IOPMAssertionID) -> Void
    private let clock: () -> Date
    /// The same moment on the Mac's clock, which can be set, and on one that only runs.
    private var moment: (set: Date, runs: ContinuousClock.Instant)

    /// Fires whenever Stay Awake flips on or off so Home can tint its quick toggle.
    var onActiveChange: ((Bool) -> Void)?
    var playsSound = true

    var isActive: Bool { ledger.state.isActive }
    var state: KeepAwakeState { ledger.state }

    init(acquireAssertion: @escaping (TimeInterval?) -> IOPMAssertionID? = KeepAwakeSource.systemAcquireAssertion,
         releaseAssertion: @escaping (IOPMAssertionID) -> Void = KeepAwakeSource.systemReleaseAssertion,
         clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        moment = (clock(), .now)
        self.acquireAssertion = acquireAssertion
        self.releaseAssertion = releaseAssertion
    }

    func start(_ host: ActivityHost) {
        self.host = host
        moment = (clock(), .now)
        clockObserver = NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clockChanged() }
        }
    }

    func clockChanged() {
        let now = (set: clock(), runs: ContinuousClock.now)
        let passed = (now.runs - moment.runs) / .seconds(1)
        send(.clockMoved(by: now.set.timeIntervalSince(moment.set) - passed))
        moment = now
    }

    func stop() {
        if let clockObserver { NotificationCenter.default.removeObserver(clockObserver) }
        clockObserver = nil
        send(.stop)
        wake(at: nil)
        releaseCurrentAssertion()
    }

    // MARK: - User Actions

    func startAwake(duration: TimeInterval?) {
        send(.start(duration: duration))
    }

    func toggle(defaultDuration: TimeInterval? = KeepAwakeLedger.defaultDuration) {
        send(.toggle(defaultDuration: defaultDuration))
    }

    func extend(by seconds: TimeInterval = 30 * 60) {
        send(.extend(by: seconds))
    }

    func stopAwake() {
        send(.stop)
    }

    // MARK: - ActionHandling

    func perform(_ action: String, on id: ActivityID) {
        guard id == KeepAwakeLedger.activityID else { return }
        switch action {
        case KeepAwakeLedger.extendActionID:
            extend(by: 30 * 60)
        case KeepAwakeLedger.noLimitActionID:
            send(.start(duration: nil))
        case KeepAwakeLedger.stopActionID:
            stopAwake()
        default:
            break
        }
    }

    func dismiss(_ id: ActivityID) {
        guard id == KeepAwakeLedger.activityID else { return }
        stopAwake()
    }

    // MARK: - Effects

    private func send(_ event: KeepAwakeEvent) {
        let wasActive = ledger.state.isActive
        for effect in ledger.reduce(event, now: clock()) {
            if case .hold(let duration) = effect {
                guard hold(for: duration) else {
                    send(.holdFailed)
                    break
                }
            } else {
                perform(effect)
            }
        }
        if ledger.state.isActive != wasActive {
            onActiveChange?(ledger.state.isActive)
        }
    }

    private func perform(_ effect: KeepAwakeEffect) {
        switch effect {
        case .hold:
            break

        case .release:
            releaseCurrentAssertion()

        case .publish(let activity, let alert):
            host?.upsert(activity, alert: alert)

        case .end(let id):
            host?.end(id)

        case .wake(let date):
            wake(at: date)

        case .chime:
            if playsSound {
                SoundEngine.shared.play(.timerDone)
            }
        }
    }

    /// The new assertion before the old one goes, so the display has no moment to sleep in.
    private func hold(for duration: TimeInterval?) -> Bool {
        let id = acquireAssertion(duration)
        releaseCurrentAssertion()
        assertionID = id
        return id != nil
    }

    private func releaseCurrentAssertion() {
        guard let id = assertionID else { return }
        assertionID = nil
        releaseAssertion(id)
    }

    private func wake(at date: Date?) {
        wakeUp?.cancel()
        wakeUp = nil
        guard let date else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(wallDeadline: .now() + max(0, date.timeIntervalSince(clock())), leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.send(.checkClock) }
        }
        timer.resume()
        wakeUp = timer
    }

    // MARK: - Native IOKit Assertion

    nonisolated static func systemAcquireAssertion(for duration: TimeInterval?) -> IOPMAssertionID? {
        var id: IOPMAssertionID = 0
        // Lilt lets go of it on time. macOS does a little later, in case Lilt hangs. Zero is no limit.
        let result = IOPMAssertionCreateWithDescription(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, "Lilt Stay Awake" as CFString, nil, nil, nil,
            duration.map { $0 + 5 } ?? 0, kIOPMAssertionTimeoutActionRelease as CFString, &id
        )
        return result == kIOReturnSuccess ? id : nil
    }

    nonisolated static func systemReleaseAssertion(_ id: IOPMAssertionID) {
        IOPMAssertionRelease(id)
    }
}
