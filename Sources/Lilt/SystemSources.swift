import AppKit
import CoreAudio
import IOKit.ps
import LiltCore

/// Watches the internal battery and Low Power Mode. Event-driven: IOKit wakes it only when the
/// power source changes, so it costs nothing in between.
@MainActor
final class PowerMonitor {
    private(set) var snapshot: PowerSnapshot?
    var onChange: ((PowerSnapshot?, PowerSnapshot) -> Void)?
    private var source: CFRunLoopSource?
    private var observer: NSObjectProtocol?

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
        observer = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func refresh() {
        guard let current = Self.read() else { return }
        let previous = snapshot
        guard current != previous else { return }
        snapshot = current
        onChange?(previous, current)
    }

    /// Injects a reading as if IOKit had reported it (debug interface only).
    func simulate(_ reading: PowerSnapshot) {
        let previous = snapshot
        snapshot = reading
        onChange?(previous, reading)
    }

    static func read() -> PowerSnapshot? {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            let plugged = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let toEmpty = description[kIOPSTimeToEmptyKey] as? Int
            let toFull = description[kIOPSTimeToFullChargeKey] as? Int
            return PowerSnapshot(level: Double(current) / Double(maximum),
                                 isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                                 isPluggedIn: plugged, isLowPowerMode: lowPower,
                                 minutesToEmpty: toEmpty.flatMap { $0 > 0 ? $0 : nil },
                                 minutesToFull: toFull.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }
}

/// Announces battery moments (plugged in, unplugged, low, critical, full, Low Power Mode) as
/// brief peeks. The rules live in `BatteryEvents`; this only feeds them readings.
@MainActor
final class BatterySource: ActivitySource {
    static let activityID: ActivityID = "battery"
    private let monitor: PowerMonitor
    private var host: ActivityHost?
    private var peekDuration: TimeInterval

    init(monitor: PowerMonitor, peekDuration: TimeInterval) {
        self.monitor = monitor
        self.peekDuration = peekDuration
    }

    func start(_ host: ActivityHost) {
        self.host = host
    }

    func stop() {
        host?.end(Self.activityID)
    }

    func powerChanged(from previous: PowerSnapshot?, to current: PowerSnapshot) {
        guard let event = BatteryEvents.event(from: previous, to: current) else { return }
        let now = Date()
        // The announcement leaves just before its peek would end, so nothing lingers in the wings.
        let activity = Activity(id: Self.activityID, source: "battery", priority: BatteryEvents.priority(for: event),
                                content: .battery(BatteryEvents.content(for: current, event: event)),
                                startedAt: now, expiresAt: now.addingTimeInterval(max(1, peekDuration - 0.05)))
        host?.upsert(activity, alert: true)
    }
}

/// Shows the volume HUD when the default output's volume or mute changes, from any source
/// (keys, Control Center, scripts), and applies volume keys when Lilt replaces the system HUD.
/// Core Audio calls back on change only.
@MainActor
final class VolumeSource: ActivitySource {
    private var host: ActivityHost?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private let queue = DispatchQueue(label: "dev.lilt.volume")
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var lastLevel: Float?
    private var lastMuted: Bool?
    private var listenedAddresses: [AudioObjectPropertyAddress] = []

    func start(_ host: ActivityHost) {
        self.host = host
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.attachToDefaultDevice() } }
        }
        deviceListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        attachToDefaultDevice()
    }

    func stop() {
        detach()
        if let deviceListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, deviceListener)
        }
    }

    private func attachToDefaultDevice() {
        detach()
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return }
        device = id
        lastLevel = readVolume()
        lastMuted = readMute()
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.volumeChanged() } }
        }
        volumeListener = listener
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            for element in [kAudioObjectPropertyElementMain, 1, 2] {
                var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
                if AudioObjectHasProperty(id, &property),
                   AudioObjectAddPropertyListenerBlock(id, &property, queue, listener) == noErr {
                    listenedAddresses.append(property)
                }
            }
        }
    }

    private func detach() {
        guard device != kAudioObjectUnknown, let volumeListener else { return }
        for var property in listenedAddresses {
            AudioObjectRemovePropertyListenerBlock(device, &property, queue, volumeListener)
        }
        listenedAddresses.removeAll()
        device = AudioObjectID(kAudioObjectUnknown)
    }

    private func volumeChanged() {
        guard let level = readVolume() else { return }
        let muted = readMute() ?? false
        defer {
            lastLevel = level
            lastMuted = muted
        }
        // Core Audio reports each channel separately; only announce a real change.
        if let lastLevel, abs(lastLevel - level) < 0.001, lastMuted == muted { return }
        host?.hud(HUDState(kind: .volume, level: Double(level), isMuted: muted, target: deviceName()))
    }

    // MARK: - Keys (when Lilt replaces the system HUD)

    private var stretches = 0

    /// Whether the default output can take this key: a settable volume, or a settable mute.
    func handles(_ key: MediaKey) -> Bool {
        guard key.isVolume, device != kAudioObjectUnknown else { return false }
        return key == .mute ? muteAddress() != nil : !volumeAddresses().isEmpty
    }

    /// Applies a volume key as macOS would and shows the HUD.
    func press(_ key: MediaKey, steps: Int) {
        guard handles(key), let level = readVolume() else { return }
        let muted = readMute() ?? false
        let change = LevelChange.press(key, level: Double(level), isMuted: muted, steps: steps)
        if change.level != Double(level) { writeVolume(Float(change.level)) }
        if change.isMuted != muted { writeMute(change.isMuted) }
        // The listener will report this change too; it is already shown.
        lastLevel = readVolume() ?? Float(change.level)
        lastMuted = change.isMuted
        stretches += change.stretch == nil ? 0 : 1
        host?.hud(HUDState(kind: .volume, level: change.level, isMuted: change.isMuted, target: deviceName(),
                           stretch: change.stretch.map { HUDStretch(direction: $0, serial: stretches) }))
    }

    /// The main element if its volume is settable, otherwise each settable channel.
    private func volumeAddresses() -> [AudioObjectPropertyAddress] {
        var addresses: [AudioObjectPropertyAddress] = []
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                      mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(device, &property),
                  AudioObjectIsPropertySettable(device, &property, &settable) == noErr, settable.boolValue else { continue }
            if element == kAudioObjectPropertyElementMain { return [property] }
            addresses.append(property)
        }
        return addresses
    }

    private func muteAddress() -> AudioObjectPropertyAddress? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &property),
              AudioObjectIsPropertySettable(device, &property, &settable) == noErr, settable.boolValue else { return nil }
        return property
    }

    private func writeVolume(_ level: Float) {
        for var property in volumeAddresses() {
            var value = Float32(level)
            AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }

    private func writeMute(_ muted: Bool) {
        guard var property = muteAddress() else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private func readVolume() -> Float? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                      mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectHasProperty(device, &property), AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr {
                return value
            }
        }
        return nil
    }

    private func readMute() -> Bool? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &property),
              AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private func deviceName() -> String? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
        return value as String
    }
}

/// Reports whether the frontmost app is fullscreen on the island's display. It re-checks only
/// when the active Space or the frontmost app changes, so it costs nothing in between. Native
/// fullscreen always switches Space; a borderless window resized over the screen in place is
/// noticed at the next app or Space change rather than polled for.
@MainActor
final class FullscreenWatcher {
    var onChange: ((Bool) -> Void)?
    private(set) var isFullscreen = false
    private var observers: [NSObjectProtocol] = []
    private let screenFrame: () -> (frame: CGRect, safeTop: CGFloat)?

    init(screenFrame: @escaping () -> (frame: CGRect, safeTop: CGFloat)?) {
        self.screenFrame = screenFrame
    }

    private var pending: DispatchWorkItem?

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleEvaluation() }
            })
        }
        evaluate()
    }

    /// Lets a Space switch finish before looking at windows; repeated notifications coalesce.
    private func scheduleEvaluation() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.evaluate() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func stop() {
        pending?.cancel()
        pending = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        if isFullscreen {
            isFullscreen = false
            onChange?(false)
        }
    }

    func evaluate() {
        let fullscreen = Self.frontmostCoversScreen(screenFrame())
        guard fullscreen != isFullscreen else { return }
        isFullscreen = fullscreen
        onChange?(fullscreen)
    }

    /// A normal-layer window of the frontmost app spanning the screen's width and reaching from
    /// the notch line (or the top) to the bottom edge.
    static func frontmostCoversScreen(_ screen: (frame: CGRect, safeTop: CGFloat)?) -> Bool {
        guard let screen, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let primary = NSScreen.screens.first else { return false }
        // CGWindowList uses top-left coordinates anchored at the primary display.
        let top = primary.frame.maxY - screen.frame.maxY
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Double],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"] else { continue }
            let coversWidth = abs(x - screen.frame.minX) < 1 && abs(width - screen.frame.width) < 1
            let startsAtTop = y - top <= screen.safeTop + 1
            let reachesBottom = abs((y + height) - (top + screen.frame.height)) < 1
            if coversWidth, startsAtTop, reachesBottom { return true }
        }
        return false
    }
}

/// Shows the brightness HUD when the user changes the built-in display's brightness, through
/// DisplayServices' change notifications, and applies brightness keys when Lilt replaces the
/// system HUD. If the private symbols are missing it does nothing.
@MainActor
final class BrightnessSource: ActivitySource {
    private typealias Register = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback?) -> Int32
    private typealias Unregister = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32
    private var host: ActivityHost?
    private var display: CGDirectDisplayID = 0
    private var registered = false
    private var lastValue: Float?
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    func start(_ host: ActivityHost) {
        self.host = host
        display = Self.builtInDisplay() ?? CGMainDisplayID()
        guard let symbol = dlsym(Self.handle, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return }
        let register = unsafeBitCast(symbol, to: Register.self)
        let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        registered = register(display, observer, { _, observer, _, _, userInfo in
            guard let observer else { return }
            let value = (userInfo as NSDictionary?)?["value"] as? Float
            let source = Unmanaged<BrightnessSource>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { source.changed(value) } }
        }) == 0
    }

    func stop() {
        guard registered, let symbol = dlsym(Self.handle, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return }
        _ = unsafeBitCast(symbol, to: Unregister.self)(display, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        registered = false
    }

    private func changed(_ value: Float?) {
        guard let value else { return }
        defer { lastValue = value }
        if let lastValue, abs(lastValue - value) < 0.001 { return }
        // Automatic changes (ambient light, dimming before sleep, the ramp after unlock) come
        // with no input; only a change right after input is the user's.
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: Self.anyInput)
        guard ObservedBrightness.showsHUD(secondsSinceInput: idle) else { return }
        host?.hud(HUDState(kind: .brightness, level: Double(value)))
    }

    /// `kCGAnyInputEventType`, which Swift does not import.
    private static let anyInput = CGEventType(rawValue: ~0)!

    // MARK: - Keys (when Lilt replaces the system HUD)

    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let getBrightness = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetBrightness.self) }
    private static let setBrightness = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetBrightness.self) }
    private var stretches = 0

    /// Whether a built-in display is online and DisplayServices can set its brightness.
    func handles(_ key: MediaKey) -> Bool {
        !key.isVolume && Self.getBrightness != nil && Self.setBrightness != nil && Self.builtInDisplay() != nil
    }

    /// Applies a brightness key to the built-in display and shows the HUD.
    func press(_ key: MediaKey, steps: Int) {
        guard !key.isVolume, let get = Self.getBrightness, let set = Self.setBrightness,
              let display = Self.builtInDisplay() else { return }
        var current: Float = 0
        guard get(display, &current) == 0 else { return }
        let change = LevelChange.press(key, level: Double(current), isMuted: false, steps: steps)
        if change.stretch == nil {
            guard set(display, Float(change.level)) == 0 else { return }
            // DisplayServices will report this change too; it is already shown.
            lastValue = Float(change.level)
        }
        stretches += change.stretch == nil ? 0 : 1
        host?.hud(HUDState(kind: .brightness, level: change.level,
                           stretch: change.stretch.map { HUDStretch(direction: $0, serial: stretches) }))
    }

    private static func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.first { CGDisplayIsBuiltin($0) != 0 }
    }
}
