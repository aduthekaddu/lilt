import AppKit
import Foundation
import IOKit.pwr_mgt
import LiltCore

/// Native macOS Stay Awake controller backed by `IOPMAssertionCreateWithName` and `KeepAwakeLedger`.
///
/// Holds a `PreventUserIdleDisplaySleep` power assertion only while active, schedules at most one
/// strict wall-clock timer for timed sessions, and always releases the assertion on stop or app exit.
@MainActor
final class KeepAwakeSource: ActivitySource, ActionHandling {
    private var host: ActivityHost?
    private var ledger = KeepAwakeLedger()
    private var assertionID: IOPMAssertionID?
    private var wakeUp: DispatchSourceTimer?
    private var clockObserver: NSObjectProtocol?
    private let acquireAssertion: () -> IOPMAssertionID?
    private let releaseAssertion: (IOPMAssertionID) -> Void

    /// Fires whenever Stay Awake flips on or off so Home can tint its quick toggle.
    var onActiveChange: ((Bool) -> Void)?
    var playsSound = true

    var isActive: Bool { ledger.state.isActive }
    var state: KeepAwakeState { ledger.state }

    init(acquireAssertion: @escaping () -> IOPMAssertionID? = KeepAwakeSource.systemAcquireAssertion,
         releaseAssertion: @escaping (IOPMAssertionID) -> Void = KeepAwakeSource.systemReleaseAssertion) {
        self.acquireAssertion = acquireAssertion
        self.releaseAssertion = releaseAssertion
    }

    func start(_ host: ActivityHost) {
        self.host = host
        clockObserver = NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(.checkClock) }
        }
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
        let effects = ledger.reduce(event, now: Date())
        for effect in effects { perform(effect) }
        if ledger.state.isActive != wasActive {
            onActiveChange?(ledger.state.isActive)
        }
    }

    private func perform(_ effect: KeepAwakeEffect) {
        switch effect {
        case .setAssertion(let hold):
            if hold {
                if assertionID == nil {
                    assertionID = acquireAssertion()
                }
            } else {
                releaseCurrentAssertion()
            }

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
        timer.schedule(wallDeadline: .now() + max(0, date.timeIntervalSinceNow), leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.send(.checkClock) }
        }
        timer.resume()
        wakeUp = timer
    }

    // MARK: - Native IOKit Assertion

    nonisolated static func systemAcquireAssertion() -> IOPMAssertionID? {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Lilt Stay Awake" as CFString,
            &id
        )
        return result == kIOReturnSuccess ? id : nil
    }

    nonisolated static func systemReleaseAssertion(_ id: IOPMAssertionID) {
        IOPMAssertionRelease(id)
    }
}
