import AppKit
import ApplicationServices
import LiltCore
import Observation

/// An active event tap for the volume and brightness keys. It asks only for system-defined
/// events, so the window server wakes it for those and nothing else; every event that is not
/// one of Lilt's keys goes back unchanged. Runs on the main run loop.
///
/// The callback decides from cached state only and returns at once: a slow audio driver must
/// never stall the tap, or the window server disables it. The changes run afterwards on the
/// main queue, in the order the keys arrived. A change that fails hands its press back: the
/// events Lilt took are re-posted, marked so the tap lets them through, and the system handles
/// them as if Lilt had never seen them.
@MainActor
final class MediaKeyTap {
    /// Whether Lilt can apply this key and show its HUD now. Asked of every event of a press,
    /// inside the callback, so it must read cached state only.
    var isEligible: ((MediaKey) -> Bool)?
    /// Changes the level by one step of `steps` and shows the HUD. False if nothing changed.
    var apply: ((MediaKey, _ steps: Int) -> Bool)?
    /// The tap stopped working and cannot be revived (Accessibility was taken away).
    var onLost: (() -> Void)?

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var claims = MediaKeyClaims()

    /// A taken event waiting for the main queue.
    private struct Work {
        let event: CGEvent
        let key: MediaKey
        let press: Int
        let applies: Bool
        let steps: Int
    }
    private var queue: [Work] = []
    private var isDrainScheduled = false

    /// Set in `eventSourceUserData` on events Lilt hands back, so the tap passes them ("Lilt").
    private static let returnedMark: Int64 = 0x4C69_6C74

    var isRunning: Bool { port != nil }

    /// Returns false if the window server refused the tap.
    func start() -> Bool {
        guard port == nil else { return true }
        let mask = CGEventMask(1) << CGEventMask(NSEvent.EventType.systemDefined.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<MediaKeyTap>.fromOpaque(context).takeUnretainedValue()
            let consume = MainActor.assumeIsolated { tap.handle(type, event) }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        claims = MediaKeyClaims()
        return true
    }

    /// Events already taken still drain: they are applied, or handed back.
    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        self.port = nil
        source = nil
    }

    /// Whether to consume the event. Reads only cached state.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The window server disables a tap that answered too slowly, or during secure input.
            // Turn it back on, unless the permission it ran under is gone.
            if AXIsProcessTrusted(), let port {
                CGEvent.tapEnable(tap: port, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onLost?() } }
            }
            return false
        default:
            break
        }
        guard type.rawValue == UInt32(NSEvent.EventType.systemDefined.rawValue),
              event.getIntegerValueField(.eventSourceUserData) != Self.returnedMark,
              let system = NSEvent(cgEvent: event),
              let press = MediaKeyPress(subtype: Int(system.subtype.rawValue), data1: system.data1) else { return false }
        let modifiers = Self.modifiers(event.flags)
        switch claims.decide(press, modifiers: modifiers, eligible: isEligible?(press.key) == true) {
        case .apply(let serial):
            enqueue(Work(event: event.copy() ?? event, key: press.key, press: serial, applies: true, steps: modifiers.steps))
            return true
        case .consume(let serial):
            enqueue(Work(event: event.copy() ?? event, key: press.key, press: serial, applies: false, steps: modifiers.steps))
            return true
        case .pass:
            return false
        }
    }

    private static func modifiers(_ flags: CGEventFlags) -> MediaKeyModifiers {
        var modifiers: MediaKeyModifiers = []
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        return modifiers
    }

    private func enqueue(_ work: Work) {
        queue.append(work)
        guard !isDrainScheduled else { return }
        isDrainScheduled = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.drain() } }
    }

    /// Runs everything queued, in order, in one pass: once a press is handed back, its later
    /// queued events are re-posted in the same pass, before the tap sees anything newer.
    private func drain() {
        isDrainScheduled = false
        while !queue.isEmpty {
            let work = queue.removeFirst()
            if claims.isReturned(work.press) {
                handBack(work.event)
            } else if work.applies, apply?(work.key, work.steps) != true {
                claims.handBack(work.press)
                handBack(work.event)
            }
            if !work.applies { claims.settle(work.press) }
        }
    }

    /// Gives a taken event to the system after all. Posting needs the same Accessibility grant
    /// as the tap; the mark lets it through the tap untouched.
    private func handBack(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.returnedMark)
        event.post(tap: .cgSessionEventTap)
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
