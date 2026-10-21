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
        refreshControls()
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
        controls = Controls()
    }

    private func volumeChanged() {
        refreshControls()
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

    /// What the default output lets Lilt change. Read when the device is attached and whenever
    /// it reports a change, so the key tap can decide without asking Core Audio.
    private struct Controls {
        /// The master (element 0) volume is settable.
        var master = false
        /// Settable channels, used only without a master control.
        var channels: [AudioObjectPropertyElement] = []
        var mute = false

        var volume: Bool { master || !channels.isEmpty }
    }

    private var controls = Controls()
    private var stretches = 0

    /// Whether the default output can take this key: a settable volume for up and down, a
    /// settable mute for mute. Cached state only; called from the key tap's callback.
    func canTake(_ key: MediaKey) -> Bool {
        guard key.isVolume, device != kAudioObjectUnknown else { return false }
        return key == .mute ? controls.mute : controls.volume
    }

    private func refreshControls() {
        var next = Controls()
        if device != kAudioObjectUnknown {
            next.master = isSettable(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain)
            if !next.master { next.channels = [1, 2].filter { isSettable(kAudioDevicePropertyVolumeScalar, $0) } }
            next.mute = isSettable(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        }
        controls = next
    }

    /// Applies a volume key as macOS would and shows the HUD. False if nothing changed, so the
    /// key goes back to the system.
    func press(_ key: MediaKey, steps: Int) -> Bool {
        guard canTake(key) else { return false }
        let muted = readMute()
        if key == .mute {
            // Mute needs no volume control: toggle it and show whatever level can be read.
            guard let muted, writeMute(!muted) else { return false }
            lastMuted = !muted
            showHUD(level: readVolume().map(Double.init) ?? Double(lastLevel ?? 0), muted: !muted, stretch: nil)
            return true
        }
        // The master alone, or each channel from its own value so their balance holds.
        let elements = controls.master ? [kAudioObjectPropertyElementMain] : controls.channels
        let readings = elements.compactMap { element in readScalar(element).map { (element, $0) } }
        guard !readings.isEmpty else { return false }
        let change = LevelChange.press(key, levels: readings.map { Double($0.1) }, isMuted: muted ?? false, steps: steps)
        var changed = false
        for ((element, old), new) in zip(readings, change.levels) where abs(new - Double(old)) > 1e-6 {
            if writeScalar(element, Float(new)) { changed = true }
        }
        let unmuted = muted == true && !change.isMuted && controls.mute && writeMute(false)
        guard changed || unmuted || change.stretch != nil else { return false }
        // The listener will report this change too; it is already shown.
        lastLevel = readVolume()
        lastMuted = muted == true && !unmuted
        showHUD(level: lastLevel.map(Double.init) ?? change.level, muted: lastMuted ?? false,
                stretch: changed || unmuted ? nil : change.stretch)
        return true
    }

    private func showHUD(level: Double, muted: Bool, stretch: LevelDirection?) {
        if stretch != nil { stretches += 1 }
        host?.hud(HUDState(kind: .volume, level: level, isMuted: muted, target: deviceName(),
                           stretch: stretch.map { HUDStretch(direction: $0, serial: stretches) }))
    }

    private func isSettable(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> Bool {
        var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &property)
            && AudioObjectIsPropertySettable(device, &property, &settable) == noErr && settable.boolValue
    }

    private func readScalar(_ element: AudioObjectPropertyElement) -> Float? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(device, &property),
              AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func writeScalar(_ element: AudioObjectPropertyElement, _ level: Float) -> Bool {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        var value = Float32(level)
        return AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    private func writeMute(_ muted: Bool) -> Bool {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    /// The master volume, or without one the loudest channel (as the HUD shows it).
    private func readVolume() -> Float? {
        readScalar(kAudioObjectPropertyElementMain) ?? [1, 2].compactMap(readScalar).max()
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

/// `kCGAnyInputEventType`, which Swift does not import.
private let anyInputEventType = CGEventType(rawValue: ~0)!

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
        refreshAvailability()
        guard let symbol = dlsym(Self.handle, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return }
        let register = unsafeBitCast(symbol, to: Register.self)
        let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        registered = register(display, observer, { _, observer, _, _, userInfo in
            guard let observer else { return }
            // Sampled here, not on the main thread: a delay on the way must not age a real press.
            let inputAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
            let value = (userInfo as NSDictionary?)?["value"] as? Float
            let source = Unmanaged<BrightnessSource>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { source.changed(value, inputAge: inputAge) } }
        }) == 0
    }

    func stop() {
        guard registered, let symbol = dlsym(Self.handle, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return }
        _ = unsafeBitCast(symbol, to: Unregister.self)(display, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        registered = false
    }

    private func changed(_ value: Float?, inputAge: TimeInterval) {
        guard let value else { return }
        defer { lastValue = value }
        if let lastValue, abs(lastValue - value) < 0.001 { return }
        // Automatic changes (ambient light, dimming before sleep, the ramp after unlock) come
        // with no input; only a change right after input is the user's.
        guard ObservedBrightness.showsHUD(inputAgeAtChange: inputAge) else { return }
        host?.hud(HUDState(kind: .brightness, level: Double(value)))
    }

    // MARK: - Keys (when Lilt replaces the system HUD)

    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let getBrightness = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetBrightness.self) }
    private static let setBrightness = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetBrightness.self) }
    private var stretches = 0
    /// A built-in display is online and DisplayServices can read and set its brightness. Read on
    /// start and when displays change, so the key tap can decide without asking.
    private var isAvailable = false

    func refreshAvailability() {
        isAvailable = Self.getBrightness != nil && Self.setBrightness != nil && Self.builtInDisplay() != nil
    }

    /// Cached state only; called from the key tap's callback.
    func canTake(_ key: MediaKey) -> Bool {
        !key.isVolume && isAvailable
    }

    /// Applies a brightness key to the built-in display and shows the HUD. False if nothing
    /// changed, so the key goes back to the system.
    func press(_ key: MediaKey, steps: Int) -> Bool {
        guard !key.isVolume, let get = Self.getBrightness, let set = Self.setBrightness,
              let display = Self.builtInDisplay() else { return false }
        var current: Float = 0
        guard get(display, &current) == 0 else { return false }
        let change = LevelChange.press(key, level: Double(current), isMuted: false, steps: steps)
        if change.stretch == nil {
            guard set(display, Float(change.level)) == 0 else { return false }
            // DisplayServices will report this change too; it is already shown.
            lastValue = Float(change.level)
        } else {
            stretches += 1
        }
        host?.hud(HUDState(kind: .brightness, level: change.level,
                           stretch: change.stretch.map { HUDStretch(direction: $0, serial: stretches) }))
        return true
    }

    private static func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.first { CGDisplayIsBuiltin($0) != 0 }
    }
}
