import AppKit
import ApplicationServices
import LiltCore
import Observation

/// An active event tap for the volume and brightness keys. It asks only for system-defined
/// events, so the window server wakes it for those and nothing else; every event that is not
/// one of Lilt's keys goes back unchanged. Runs on the main run loop.
@MainActor
final class MediaKeyTap {
    /// Whether Lilt can change this level and show its HUD now. Asked once per press.
    var canTake: ((MediaKey) -> Bool)?
    /// Changes the level by one step of `steps` and shows the HUD.
    var apply: ((MediaKey, _ steps: Int) -> Void)?
    /// The tap stopped working and cannot be revived (Accessibility was taken away).
    var onLost: (() -> Void)?

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var claims = MediaKeyClaims()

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

    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        self.port = nil
        source = nil
    }

    /// Whether to consume the event.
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
              let system = NSEvent(cgEvent: event),
              let press = MediaKeyPress(subtype: Int(system.subtype.rawValue), data1: system.data1) else { return false }
        let shift = event.flags.contains(.maskShift), option = event.flags.contains(.maskAlternate)
        let isNewPress = press.isDown && !press.isRepeat
        let canTake = isNewPress && !LevelStep.isSystemShortcut(shift: shift, option: option) && self.canTake?(press.key) == true
        switch claims.decide(press, canTake: canTake) {
        case .apply:
            apply?(press.key, LevelStep.steps(shift: shift, option: option))
            return true
        case .consume:
            return true
        case .pass:
            return false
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
