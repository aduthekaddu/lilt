import AppKit
import ApplicationServices
import LiltCore
import Observation

/// When the key tap last passed a brightness key event to macOS, and whether a tap is running,
/// for the brightness source's observed changes. Written on the tap's thread and on main, read
/// on DisplayServices' callback thread.
final class BrightnessKeyPasses: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var lastPass: TimeInterval?

    func read() -> (running: Bool, lastPass: TimeInterval?) {
        lock.lock()
        defer { lock.unlock() }
        return (running, lastPass)
    }

    func record(_ time: TimeInterval) {
        lock.lock()
        lastPass = time
        lock.unlock()
    }

    func setRunning(_ on: Bool) {
        lock.lock()
        running = on
        lock.unlock()
    }
}

/// Values the volume and brightness listeners observed, waiting for the key tap's session to
/// read them before its next key (`PendingIntent.observe`). Posted from Core Audio's and
/// DisplayServices' callback threads, drained on the tap's thread. Collects only while a session
/// runs, and keeps at most `capacity` values (the oldest go first).
final class ObservationInbox: @unchecked Sendable {
    static let capacity = 256
    private let lock = NSLock()
    private var collecting = false
    private var values: [LevelObservation] = []

    var isCollecting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return collecting
    }

    func post(_ observation: LevelObservation) {
        lock.lock()
        defer { lock.unlock() }
        guard collecting else { return }
        values.append(observation)
        if values.count > Self.capacity { values.removeFirst(values.count - Self.capacity) }
    }

    /// Everything posted since the last drain, in the order it was sampled (threads can post out of order).
    func drain() -> [LevelObservation] {
        lock.lock()
        let drained = values
        values.removeAll()
        lock.unlock()
        return drained.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    func setCollecting(_ on: Bool) {
        lock.lock()
        collecting = on
        values.removeAll()
        lock.unlock()
    }
}

/// An active event tap for the volume and brightness keys. It asks only for system-defined
/// events, so the window server wakes it for those and nothing else; every event that is not
/// one of Lilt's keys goes back unchanged.
///
/// Each run is a `TapSession` on its own thread and run loop, asleep until a key arrives. The
/// session handles each key synchronously inside its callback, in arrival order: it decides from
/// a snapshot of what the main thread knows (`MediaKeySnapshot`) whether the key's control is
/// Lilt's (`MediaKeyDecider`, `KeyOwnership`); if so it applies the change there (`LevelKeys`)
/// and consumes the event unless nothing was submitted, in which case the original event goes
/// back to macOS in its place. HUDs go to the main queue, which keeps them in order.
final class MediaKeyTap: @unchecked Sendable {
    /// Called on the main queue with each HUD, in order.
    var showHUD: (@MainActor (HUDState) -> Void)?
    /// The tap stopped working and cannot be revived (Accessibility was taken away). Main queue.
    var onLost: (@MainActor () -> Void)?
    /// Told when the tap passes a brightness key, and whether a tap runs. Set before `start`.
    var brightnessPasses: BrightnessKeyPasses?
    /// Where the sources post what their listeners observe. Set before `start`.
    var observations: ObservationInbox?

    /// How long a tap the window server disabled stays off before Lilt turns it back on. A
    /// stalled driver gets the timeout; keys go to macOS meanwhile, and Lilt never spins.
    static let reenableDelay: TimeInterval = 1
    /// How long `start` waits for a stopping session to finish its callback and tear down.
    static let teardownWait: TimeInterval = 2

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private let lock = NSLock()
    private var snapshot = MediaKeySnapshot()
    /// The running session's ownership after its latest key, for the debug state.
    private var ownership: KeyOwnership?
    // Main thread only.
    private var session: TapSession?
    private var stopping: TapSession?

    /// Called on the main thread whenever the island or the hardware changes.
    func updateSnapshot(_ change: (inout MediaKeySnapshot) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&snapshot)
    }

    fileprivate func currentSnapshot() -> MediaKeySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    fileprivate func publish(_ ownership: KeyOwnership?) {
        lock.lock()
        self.ownership = ownership
        lock.unlock()
    }

    /// Each control's owner now, while a session runs.
    func keyOwners() -> [KeyControl: KeyOwner]? {
        lock.lock()
        defer { lock.unlock() }
        return ownership?.owners(snapshot: snapshot, now: Self.now)
    }

    /// Returns false if the window server refused the tap, or a stopping session did not finish
    /// in time. Never runs two sessions at once.
    @MainActor func start() -> Bool {
        guard session == nil else { return true }
        if let stopping {
            guard stopping.finished.wait(timeout: .now() + Self.teardownWait) == .success else { return false }
            stopping.finished.signal()
            self.stopping = nil
        }
        let session = TapSession(tap: self, now: Self.now)
        let mask = CGEventMask(1) << CGEventMask(NSEvent.EventType.systemDefined.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let session = Unmanaged<TapSession>.fromOpaque(context).takeUnretainedValue()
            return session.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        // The session outlives every callback: its thread holds it until the run loop ends.
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(session).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        session.port = port
        session.source = source
        // Everything main will know about this session is published before its thread can run
        // a callback; afterwards main reads only what the session publishes under the lock.
        publish(session.initialOwnership)
        observations?.setCollecting(true)
        brightnessPasses?.setRunning(true)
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

    /// Marks the session stopping and tears it down on its own run loop, after any callback in
    /// progress. Keys reaching it meanwhile pass unchanged, in order.
    @MainActor func stop() {
        guard let session else { return }
        self.session = nil
        stopping = session
        publish(nil)
        observations?.setCollecting(false)
        session.beginStopping { [weak self, weak session] in
            guard let self, let session, self.stopping === session else { return }
            self.stopping = nil
        }
    }
}

/// One run of the tap: its port, its thread's run loop, and everything it decides with (its
/// ownership, its `LevelKeys` and their intents). `decider` and `keys` are touched only on the
/// tap's thread; the flags under `lock` are shared with main and the re-enable timer.
private final class TapSession: @unchecked Sendable {
    var port: CFMachPort?
    var source: CFRunLoopSource?
    var loop: CFRunLoop?
    /// Signalled once the teardown has run.
    let finished = DispatchSemaphore(value: 0)
    private unowned let tap: MediaKeyTap
    private var decider: MediaKeyDecider
    private let keys = LevelKeys()

    private let lock = NSLock()
    private var isStopping = false
    private var reenablePending = false

    /// The ownership the session starts with, published by main before the thread starts. After
    /// that, `decider` is the tap thread's alone.
    let initialOwnership: KeyOwnership

    init(tap: MediaKeyTap, now: TimeInterval) {
        self.tap = tap
        decider = MediaKeyDecider(now: now, outputGeneration: tap.currentSnapshot().outputGeneration)
        initialOwnership = decider.ownership
    }

    private var stopping: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isStopping
    }

    /// Whether to consume the event. Runs on the tap's thread.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard !stopping else { return false }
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
        // What the listeners saw since the last key resolves or clears Lilt's pending writes first.
        for observation in tap.observations?.drain() ?? [] { keys.observe(observation) }
        let snapshot = tap.currentSnapshot()
        let outcome = decider.handle(press, modifiers: Self.modifiers(event.flags), snapshot: snapshot,
                                     now: MediaKeyTap.now) { key, steps in
            // The whole transaction is timed: reads, writes and readback.
            let start = MediaKeyTap.now
            let result = keys.press(key, steps: steps, snapshot: snapshot)
            return KeyTransaction(result, duration: MediaKeyTap.now - start)
        }
        tap.publish(decider.ownership)
        guard case .consumed(let hud) = outcome else {
            if press.key.control == .brightness { tap.brightnessPasses?.record(MediaKeyTap.now) }
            return false
        }
        if let hud, let showHUD = tap.showHUD {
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

    /// Runs `block` on the tap's thread, after any callback in progress.
    private func perform(_ block: @escaping () -> Void) {
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(loop)
    }

    /// The window server disabled the tap: a callback took too long (a stalled driver), or
    /// secure input is on. Keys go to macOS unseen while it is off, so brightness observation
    /// treats the tap as not running (the heuristic applies to them). A second later, on the tap's
    /// thread, Lilt turns it back on and starts a new generation of every control, unless the
    /// session is stopping or the permission is gone. The running flag changes only under the
    /// session's lock, together with the stopping check, so a stop cannot be overtaken.
    private func scheduleReenable() {
        lock.lock()
        let schedule = !isStopping && !reenablePending
        if !isStopping { tap.brightnessPasses?.setRunning(false) }
        if schedule { reenablePending = true }
        lock.unlock()
        guard schedule else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + MediaKeyTap.reenableDelay) { [self] in
            perform { [self] in
                guard let port else { return }
                guard AXIsProcessTrusted() else {
                    lock.lock()
                    reenablePending = false
                    lock.unlock()
                    if let onLost = tap.onLost { DispatchQueue.main.async { MainActor.assumeIsolated { onLost() } } }
                    return
                }
                lock.lock()
                reenablePending = false
                let live = !isStopping
                if live { tap.brightnessPasses?.setRunning(true) }
                lock.unlock()
                guard live else { return }
                decider.restartAll(now: MediaKeyTap.now)
                tap.publish(decider.ownership)
                CGEvent.tapEnable(tap: port, enable: true)
            }
        }
    }

    /// Called on the main thread. The teardown runs on the tap's own run loop, after any
    /// callback in progress: it disables and invalidates the tap, removes its source, stops the
    /// run loop and tells main.
    func beginStopping(_ ended: @escaping @MainActor () -> Void) {
        lock.lock()
        isStopping = true
        tap.brightnessPasses?.setRunning(false)
        lock.unlock()
        perform { [self] in
            if let port {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            if let loop {
                if let source { CFRunLoopRemoveSource(loop, source, .commonModes) }
                CFRunLoopStop(loop)
            }
            finished.signal()
            DispatchQueue.main.async { MainActor.assumeIsolated { ended() } }
        }
    }
}

/// What the key tap asks of macOS. Tests replace it, so no test asks for a permission.
struct KeyTapSystem {
    /// Whether Lilt has the Accessibility permission.
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }
    /// Has macOS show its Accessibility prompt.
    var askForTrust: () -> Void = {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}

/// The opt-in replacement of the system volume and brightness HUD. It runs the key tap while
/// the setting is on and Lilt has the Accessibility permission; otherwise Lilt observes changes
/// and its HUD appears beside the system's. Lilt never grants itself the permission: it asks
/// macOS to prompt when the user turns the setting on, never at launch, and points to System
/// Settings.
@MainActor @Observable
final class SystemHUDReplacement {
    enum Status: String, Equatable {
        case off
        case needsAccessibility
        case active
        /// Trusted, but the window server refused the tap.
        case unavailable
    }

    private(set) var status: Status = .off
    @ObservationIgnored private(set) var isWanted = false
    @ObservationIgnored let tap = MediaKeyTap()
    @ObservationIgnored private let system: KeyTapSystem

    static let accessibilitySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    init(system: KeyTapSystem = KeyTapSystem()) {
        self.system = system
        tap.onLost = { [weak self] in self?.refresh() }
    }

    /// With `mayAsk`, which only the user changing the settings passes, turning the replacement on
    /// has macOS show its Accessibility prompt. Without it a missing permission only shows in `status`.
    func setWanted(_ wanted: Bool, mayAsk: Bool) {
        let turnedOn = wanted && !isWanted
        isWanted = wanted
        if turnedOn, mayAsk { system.askForTrust() }
        refresh()
    }

    /// Re-checks the permission (on app activation and when settings open) and starts or stops the tap.
    func refresh() {
        let next: Status
        if !isWanted {
            next = .off
        } else if !system.isTrusted() {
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
