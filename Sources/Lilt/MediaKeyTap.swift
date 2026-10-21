import AppKit
import ApplicationServices
import LiltCore
import Observation

/// An active event tap for the volume and brightness keys. It asks only for system-defined
/// events, so the window server wakes it for those and nothing else; every event that is not
/// one of Lilt's keys goes back unchanged.
///
/// The tap runs on its own thread and run loop, asleep until a key arrives, and handles each key
/// synchronously inside its callback, in arrival order (`MediaKeyDecider`): it decides from a
/// snapshot of what the main thread knows, applies the change there on the tap's thread (fast
/// Core Audio and DisplayServices calls, never on main), and consumes the event only if every
/// write succeeded. Otherwise it returns the original event, so macOS handles that key in its
/// place. HUDs go to the main queue, which keeps them in order. Nothing is ever pending, so
/// stopping needs no draining.
final class MediaKeyTap: @unchecked Sendable {
    /// Changes the level by one step of `steps` and returns the HUD to show, or nil if anything
    /// failed (the key then goes to macOS). Called on the tap's thread. Set before `start`.
    var apply: (@Sendable (MediaKey, _ steps: Int) -> HUDState?)?
    /// Called on the main queue with each HUD, in order.
    var showHUD: (@MainActor (HUDState) -> Void)?
    /// The tap stopped working and cannot be revived (Accessibility was taken away). Main queue.
    var onLost: (@MainActor () -> Void)?

    /// How long a tap the window server disabled stays off before Lilt turns it back on. A
    /// stalled driver gets the timeout; keys go to macOS meanwhile, and Lilt never spins.
    static let reenableDelay: TimeInterval = 1

    private let lock = NSLock()
    private var eligibility = MediaKeyEligibility()
    // Main thread only.
    private var session: TapSession?

    /// Called on the main thread whenever the island or the hardware changes.
    func updateEligibility(_ change: (inout MediaKeyEligibility) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&eligibility)
    }

    fileprivate func snapshot() -> MediaKeyEligibility {
        lock.lock()
        defer { lock.unlock() }
        return eligibility
    }

    /// Returns false if the window server refused the tap.
    @MainActor func start() -> Bool {
        guard session == nil else { return true }
        let session = TapSession(eligibility: { [unowned self] in self.snapshot() }, apply: apply, showHUD: showHUD, onLost: onLost)
        let mask = CGEventMask(1) << CGEventMask(NSEvent.EventType.systemDefined.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let session = Unmanaged<TapSession>.fromOpaque(context).takeUnretainedValue()
            return session.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        // The session outlives every callback: the tap thread holds it until its run loop ends.
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(session).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        session.port = port
        session.source = source
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            session.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(session.loop, session.source, .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Lilt media key tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        CGEvent.tapEnable(tap: port, enable: true)
        self.session = session
        return true
    }

    /// Nothing is pending: every key was answered inside its callback.
    @MainActor func stop() {
        guard let session else { return }
        self.session = nil
        session.end()
    }
}

/// One run of the tap: its port, its thread's run loop and the press it is in the middle of.
/// `decider` is touched only on the tap's thread.
private final class TapSession: @unchecked Sendable {
    var port: CFMachPort?
    var source: CFRunLoopSource?
    var loop: CFRunLoop?
    private var decider = MediaKeyDecider()
    private let eligibility: () -> MediaKeyEligibility
    private let apply: (@Sendable (MediaKey, Int) -> HUDState?)?
    private let showHUD: (@MainActor (HUDState) -> Void)?
    private let onLost: (@MainActor () -> Void)?

    private let lock = NSLock()
    private var ended = false
    private var reenablePending = false

    init(eligibility: @escaping () -> MediaKeyEligibility, apply: (@Sendable (MediaKey, Int) -> HUDState?)?,
         showHUD: (@MainActor (HUDState) -> Void)?, onLost: (@MainActor () -> Void)?) {
        self.eligibility = eligibility
        self.apply = apply
        self.showHUD = showHUD
        self.onLost = onLost
    }

    /// Whether to consume the event. Runs on the tap's thread.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            scheduleReenable()
            return false
        default:
            break
        }
        guard type.rawValue == UInt32(NSEvent.EventType.systemDefined.rawValue),
              let system = NSEvent(cgEvent: event),
              let press = MediaKeyPress(subtype: Int(system.subtype.rawValue), data1: system.data1) else { return false }
        let outcome = decider.handle(press, modifiers: Self.modifiers(event.flags),
                                     eligible: eligibility().allows(press.key)) { key, steps in apply?(key, steps) }
        guard case .consumed(let hud) = outcome else { return false }
        if let hud, let showHUD {
            DispatchQueue.main.async { MainActor.assumeIsolated { showHUD(hud) } }
        }
        return true
    }

    private static func modifiers(_ flags: CGEventFlags) -> MediaKeyModifiers {
        var modifiers: MediaKeyModifiers = []
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        return modifiers
    }

    /// The window server disabled the tap: a callback took too long (a stalled driver), or
    /// secure input is on. Keys go to macOS while it is off; turn it back on once, a second
    /// later, unless the session ended or the permission is gone.
    private func scheduleReenable() {
        lock.lock()
        let schedule = !ended && !reenablePending
        if schedule { reenablePending = true }
        lock.unlock()
        guard schedule else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + MediaKeyTap.reenableDelay) { [self] in
            lock.lock()
            reenablePending = false
            let live = !ended
            lock.unlock()
            guard live, let port else { return }
            if AXIsProcessTrusted() {
                CGEvent.tapEnable(tap: port, enable: true)
            } else if let onLost {
                DispatchQueue.main.async { MainActor.assumeIsolated { onLost() } }
            }
        }
    }

    /// Called on the main thread. A callback already running on the tap's thread finishes first
    /// and answers its key; nothing else is pending.
    func end() {
        lock.lock()
        ended = true
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop {
            if let source { CFRunLoopRemoveSource(loop, source, .commonModes) }
            CFRunLoopStop(loop)
        }
    }
}

/// The opt-in replacement of the system volume and brightness HUD. It runs the key tap while
/// the setting is on and Lilt has the Accessibility permission; otherwise Lilt observes changes
/// and its HUD appears beside the system's. Lilt never grants itself the permission: it asks
/// macOS to prompt once, when the setting is turned on, and points to System Settings.
@MainActor @Observable
final class SystemHUDReplacement {
    enum Status: Equatable {
        case off
        case needsAccessibility
        case active
        /// Trusted, but the window server refused the tap.
        case unavailable
    }

    private(set) var status: Status = .off
    @ObservationIgnored private(set) var isWanted = false
    @ObservationIgnored let tap = MediaKeyTap()

    static let accessibilitySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    init() {
        tap.onLost = { [weak self] in self?.refresh() }
    }

    /// Turning the setting on asks macOS to show its Accessibility prompt.
    func setWanted(_ wanted: Bool) {
        let turnedOn = wanted && !isWanted
        isWanted = wanted
        if turnedOn {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        refresh()
    }

    /// Re-checks the permission (on app activation and when settings open) and starts or stops the tap.
    func refresh() {
        let next: Status
        if !isWanted {
            next = .off
        } else if !AXIsProcessTrusted() {
            next = .needsAccessibility
        } else {
            next = tap.start() ? .active : .unavailable
        }
        if next != .active { tap.stop() }
        if status != next { status = next }
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(Self.accessibilitySettings)
    }
}
