import AppKit
import ApplicationServices
import LiltCore
import Observation

/// An active event tap for the volume and brightness keys. It asks only for system-defined
/// events, so the window server wakes it for those and nothing else; every event that is not
/// one of Lilt's keys goes back unchanged.
///
/// Three places, so none can hold up another: the tap runs on its own thread and run loop and
/// decides from cached state only (`MediaKeyEligibility`, `MediaKeyQueue`), returning at once;
/// the device work runs on a serial worker queue, in the order the keys arrived; HUDs go to
/// the main queue. A key Lilt cannot apply is re-posted, marked so the tap lets it through, and
/// the system handles it as if Lilt had never seen it (`MediaKeyQueue` keeps the order).
final class MediaKeyTap: @unchecked Sendable {
    /// Changes the level by one step of `steps` and returns the HUD to show, or nil if it could
    /// not (the key then goes to the system). Called on the worker queue.
    var apply: (@Sendable (MediaKey, _ steps: Int) -> HUDState?)?
    /// Called on the main queue with each HUD, in order.
    var showHUD: (@MainActor (HUDState) -> Void)?
    /// The tap stopped working and cannot be revived (Accessibility was taken away). Main queue.
    var onLost: (@MainActor () -> Void)?

    /// Everything the tap thread, the worker and the main thread share, under `lock`.
    private struct Shared {
        var queue = MediaKeyQueue()
        var eligibility = MediaKeyEligibility()
        /// Copies of queued events, by queue entry id, for re-posting.
        var events: [Int: CGEvent] = [:]
        var isDraining = false
        var port: CFMachPort?
    }

    private let lock = NSLock()
    private var shared = Shared()
    private let worker = DispatchQueue(label: "dev.lilt.media-keys", qos: .userInteractive)
    // Main thread only.
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?

    /// Set in `eventSourceUserData` on events Lilt hands back, so the tap passes them ("Lilt").
    private static let returnedMark: Int64 = 0x4C69_6C74

    private func locked<T>(_ body: (inout Shared) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&shared)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Called on the main thread whenever the island or the hardware changes.
    func updateEligibility(_ change: (inout MediaKeyEligibility) -> Void) {
        locked { change(&$0.eligibility) }
    }

    /// Returns false if the window server refused the tap.
    @MainActor func start() -> Bool {
        guard source == nil else { return true }
        let mask = CGEventMask(1) << CGEventMask(NSEvent.EventType.systemDefined.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<MediaKeyTap>.fromOpaque(context).takeUnretainedValue()
            return tap.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        locked {
            $0.port = port
            $0.queue.restart()
        }
        // The thread sleeps in its run loop until the window server sends a key: no idle wakeups.
        let box = RunLoopBox(source)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(box.loop, box.source, .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Lilt media key tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = box.loop
        self.source = source
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Events already queued still drain, to the system.
    @MainActor func stop() {
        guard let source else { return }
        let port = locked { shared -> CFMachPort? in
            shared.queue.fallBack()
            defer { shared.port = nil }
            return shared.port
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoop {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CFRunLoopStop(runLoop)
        }
        self.source = nil
        runLoop = nil
        scheduleDrain()
    }

    // MARK: Tap thread

    /// Whether to consume the event. Reads only cached state, under the lock, and returns at once.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The window server disables a tap that answered too slowly, or during secure input.
            // Turn it back on, unless the permission it ran under is gone.
            if AXIsProcessTrusted(), let port = locked({ $0.port }) {
                CGEvent.tapEnable(tap: port, enable: true)
            } else if let onLost {
                DispatchQueue.main.async { MainActor.assumeIsolated { onLost() } }
            }
            return false
        default:
            break
        }
        guard type.rawValue == UInt32(NSEvent.EventType.systemDefined.rawValue) else { return false }
        if event.getIntegerValueField(.eventSourceUserData) == Self.returnedMark {
            locked { $0.queue.returned(now: Self.now) }
            return false
        }
        guard let system = NSEvent(cgEvent: event),
              let press = MediaKeyPress(subtype: Int(system.subtype.rawValue), data1: system.data1) else { return false }
        let modifiers = Self.modifiers(event.flags)
        let copy = event.copy() ?? event
        let (queued, drain) = locked { shared -> (Bool, Bool) in
            guard let id = shared.queue.admit(press, modifiers: modifiers, eligible: shared.eligibility.allows(press.key),
                                              now: Self.now) else { return (false, false) }
            shared.events[id] = copy
            defer { shared.isDraining = true }
            return (true, !shared.isDraining)
        }
        if drain { worker.async { self.drain() } }
        return queued
    }

    private static func modifiers(_ flags: CGEventFlags) -> MediaKeyModifiers {
        var modifiers: MediaKeyModifiers = []
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        return modifiers
    }

    // MARK: Worker queue

    private func scheduleDrain() {
        let start = locked { shared -> Bool in
            defer { shared.isDraining = true }
            return !shared.isDraining
        }
        if start { worker.async { self.drain() } }
    }

    /// Takes queued events in order until none is left. Device work happens outside the lock.
    private func drain() {
        while true {
            let next = locked { shared -> (MediaKeyQueue.Step, CGEvent?)? in
                guard let step = shared.queue.next(eligible: shared.eligibility.allows, now: Self.now) else {
                    shared.isDraining = false
                    return nil
                }
                switch step {
                case .apply(let entry): return (step, shared.events[entry.id])
                case .drop(let entry), .repost(let entry): return (step, shared.events.removeValue(forKey: entry.id))
                }
            }
            guard let (step, event) = next else { return }
            switch step {
            case .drop:
                continue
            case .repost:
                if let event { handBack(event) }
            case .apply(let entry):
                guard case .apply(_, let steps) = entry.route else { continue }
                let hud = apply?(entry.press.key, steps)
                if let hud, let showHUD {
                    DispatchQueue.main.async { MainActor.assumeIsolated { showHUD(hud) } }
                }
                let fallback = locked { shared -> CGEvent? in
                    let event = shared.events.removeValue(forKey: entry.id)
                    return shared.queue.resolve(applied: hud != nil, now: Self.now) == nil ? nil : event
                }
                if let fallback { handBack(fallback) }
            }
        }
    }

    /// Gives a taken event to the system after all. Posting needs the same Accessibility grant
    /// as the tap; the mark lets it through the tap untouched.
    private func handBack(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.returnedMark)
        event.post(tap: .cgSessionEventTap)
    }
}

/// Hands the tap's run loop source to its thread, and the thread's run loop back.
private final class RunLoopBox: @unchecked Sendable {
    let source: CFRunLoopSource
    var loop: CFRunLoop?

    init(_ source: CFRunLoopSource) {
        self.source = source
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
