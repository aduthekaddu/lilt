import AppKit
import LiltCore

/// Follows the Mac, its displays and the user's session through sleep and wake, and says when to rest and when to
/// come back (`WakeCycle` decides). It listens to notifications only, so it costs nothing in between.
@MainActor
final class SleepWatcher {
    var onRest: () -> Void = {}
    /// The displays have settled after a wake.
    var onRecover: () -> Void = {}
    var isResting: Bool { cycle.isResting }

    private var cycle = WakeCycle()
    private var observers: [NSObjectProtocol] = []
    private let workspace: NotificationCenter
    private let displaysAreAsleep: () -> Bool
    private let sessionIsOnScreen: () -> Bool
    private let after: (TimeInterval, DispatchWorkItem) -> Void
    private var settle: DispatchWorkItem?
    private var nextLook: DispatchWorkItem?
    /// How often, and after how long, dark displays are looked at again after a wake.
    private static let looks = 5, lookAfter: TimeInterval = 2

    /// Tests replace the notifications, the displays and the clock.
    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         displaysAreAsleep: @escaping () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 },
         sessionIsOnScreen: @escaping () -> Bool = { (CGSessionCopyCurrentDictionary() as? [String: Any])?[kCGSessionOnConsoleKey as String] as? Bool ?? true },
         after: @escaping (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }) {
        self.workspace = workspace
        self.displaysAreAsleep = displaysAreAsleep
        self.sessionIsOnScreen = sessionIsOnScreen
        self.after = after
    }

    func start() {
        guard observers.isEmpty else { return }
        for (name, event) in [(NSWorkspace.willSleepNotification, WakeCycle.Event.slept(.system)),
                              (NSWorkspace.didWakeNotification, .woke(.system)),
                              (NSWorkspace.screensDidSleepNotification, .slept(.displays)),
                              (NSWorkspace.screensDidWakeNotification, .woke(.displays)),
                              (NSWorkspace.sessionDidResignActiveNotification, .slept(.session)),
                              (NSWorkspace.sessionDidBecomeActiveNotification, .woke(.session))] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reported(event) }
            })
        }
        // An app that starts in a session behind another user's was told so before it could listen.
        if !sessionIsOnScreen() { send(.slept(.session)) }
    }

    func stop() {
        observers.forEach(workspace.removeObserver)
        observers = []
        for work in [settle, nextLook] { work?.cancel() }
        (settle, nextLook) = (nil, nil)
    }

    /// The displays were connected, disconnected or rearranged.
    func screensChanged() { reported(.screensChanged) }

    private func reported(_ event: WakeCycle.Event) {
        send(event)
        nextLook?.cancel()
        switch event {
        case .woke, .screensChanged: lookAtDisplays(again: Self.looks)
        case .slept, .settled: break
        }
    }

    /// The report that the displays are lit can be missing, as after a wake with the lid closed. Their own word
    /// counts then, so the island is never away for good. They can light up a moment after the Mac, too.
    private func lookAtDisplays(again: Int) {
        guard cycle.isResting else { return }
        guard displaysAreAsleep() else { return send(.woke(.displays)) }
        guard again > 0 else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.lookAtDisplays(again: again - 1) } }
        nextLook = work
        after(Self.lookAfter, work)
    }

    private func send(_ event: WakeCycle.Event) {
        for effect in cycle.handle(event, at: Date()) {
            switch effect {
            case .rest:
                onRest()
            case .settle(let wait):
                settle?.cancel()
                let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.send(.settled) } }
                settle = work
                after(wait, work)
            case .recover:
                onRecover()
            }
        }
    }
}
