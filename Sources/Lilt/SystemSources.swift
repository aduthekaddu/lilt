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

/// The default output device's volume and mute, through Core Audio. Not tied to a thread: the
/// volume source reads it on the main thread, the key tap on its own thread.
struct OutputDevice {
    let id: AudioObjectID

    static func defaultOutput() -> OutputDevice? {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return OutputDevice(id: id)
    }

    static let channels: [AudioObjectPropertyElement] = [1, 2]

    private func address(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    func has(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> Bool {
        var property = address(selector, element)
        return AudioObjectHasProperty(id, &property)
    }

    func isSettable(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> Bool {
        var property = address(selector, element)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(id, &property)
            && AudioObjectIsPropertySettable(id, &property, &settable) == noErr && settable.boolValue
    }

    func scalar(_ element: AudioObjectPropertyElement) -> Float? {
        var property = address(kAudioDevicePropertyVolumeScalar, element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(id, &property),
              AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    func setScalar(_ element: AudioObjectPropertyElement, _ level: Float) -> Bool {
        var property = address(kAudioDevicePropertyVolumeScalar, element)
        var value = Float32(level)
        return AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    func mute() -> Bool? {
        var property = address(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(id, &property),
              AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    func setMute(_ muted: Bool) -> Bool {
        var property = address(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    /// The master volume, or without one the loudest channel (as the HUD shows it).
    func volume() -> Float? {
        scalar(kAudioObjectPropertyElementMain) ?? Self.channels.compactMap(scalar).max()
    }

    /// The elements a volume key changes: the master if it is settable, otherwise each settable channel.
    func volumeElements() -> [AudioObjectPropertyElement] {
        if isSettable(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        return Self.channels.filter { isSettable(kAudioDevicePropertyVolumeScalar, $0) }
    }

    func name() -> String? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
        return value as String
    }
}

/// Shows the volume HUD when the default output's volume or mute changes, from any source
/// (keys, Control Center, scripts). Core Audio calls back on change only. It also tells the key
/// tap which volume keys the output can take, so the tap never has to ask Core Audio.
@MainActor
final class VolumeSource: ActivitySource {
    private var host: ActivityHost?
    private var device: OutputDevice?
    private let queue = DispatchQueue(label: "dev.lilt.volume")
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var lastLevel: Float?
    private var lastMuted: Bool?
    private var listenedAddresses: [AudioObjectPropertyAddress] = []
    /// Whether the output's volume and mute are settable. Read when the device is attached and
    /// whenever it reports a change.
    private(set) var controls: (volume: Bool, mute: Bool) = (false, false)
    var onControlsChange: (((volume: Bool, mute: Bool)) -> Void)?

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
        guard let device = OutputDevice.defaultOutput() else { return }
        self.device = device
        refreshControls()
        lastLevel = device.volume()
        lastMuted = device.mute()
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.volumeChanged() } }
        }
        volumeListener = listener
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            for element in [kAudioObjectPropertyElementMain] + OutputDevice.channels {
                var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
                if device.has(selector, element),
                   AudioObjectAddPropertyListenerBlock(device.id, &property, queue, listener) == noErr {
                    listenedAddresses.append(property)
                }
            }
        }
    }

    private func detach() {
        guard let device, let volumeListener else { return }
        for var property in listenedAddresses {
            AudioObjectRemovePropertyListenerBlock(device.id, &property, queue, volumeListener)
        }
        listenedAddresses.removeAll()
        self.device = nil
        refreshControls()
    }

    private func refreshControls() {
        let next = device.map { (volume: !$0.volumeElements().isEmpty, mute: $0.isSettable(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)) }
            ?? (volume: false, mute: false)
        guard next != controls else { return }
        controls = next
        onControlsChange?(next)
    }

    private func volumeChanged() {
        refreshControls()
        guard let device, let level = device.volume() else { return }
        let muted = device.mute() ?? false
        defer {
            lastLevel = level
            lastMuted = muted
        }
        // Core Audio reports each channel separately; only announce a real change.
        if let lastLevel, abs(lastLevel - level) < 0.001, lastMuted == muted { return }
        host?.hud(HUDState(kind: .volume, level: Double(level), isMuted: muted, target: device.name()))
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

/// The built-in display's brightness through DisplayServices, loaded with `dlsym`. Not tied
/// to a thread.
enum DisplayBrightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getter = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Get.self) }
    private static let setter = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: Set.self) }

    /// A built-in display is online and its brightness can be read and set.
    static var isAvailable: Bool { getter != nil && setter != nil && builtInDisplay() != nil }

    static func get(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        guard let getter, getter(display, &value) == 0 else { return nil }
        return value
    }

    static func set(_ display: CGDirectDisplayID, _ value: Float) -> Bool {
        guard let setter else { return false }
        return setter(display, value) == 0
    }

    static func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.first { CGDisplayIsBuiltin($0) != 0 }
    }
}

/// `kCGAnyInputEventType`, which Swift does not import.
private let anyInputEventType = CGEventType(rawValue: ~0)!
/// `NSEvent.EventType.systemDefined` (14), the type brightness and volume keys arrive as.
private let systemDefinedEventType = CGEventType(rawValue: 14)!

/// Shows the brightness HUD when the user changes the built-in display's brightness, through
/// DisplayServices' change notifications. If the private symbols are missing it does nothing.
/// It also tells the key tap whether brightness keys can be taken.
@MainActor
final class BrightnessSource: ActivitySource {
    private typealias Register = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback?) -> Int32
    private typealias Unregister = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32
    private var host: ActivityHost?
    private var display: CGDirectDisplayID = 0
    private var registered = false
    private var lastValue: Float?
    /// Read on start and when displays change.
    private(set) var isAvailable = false
    var onAvailabilityChange: ((Bool) -> Void)?

    func start(_ host: ActivityHost) {
        self.host = host
        display = DisplayBrightness.builtInDisplay() ?? CGMainDisplayID()
        refreshAvailability()
        guard let symbol = dlsym(DisplayBrightness.handle, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return }
        let register = unsafeBitCast(symbol, to: Register.self)
        let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        registered = register(display, observer, { _, observer, _, _, userInfo in
            guard let observer else { return }
            // Sampled here, not on the main thread: a delay on the way must not age a real press.
            // The media key age is the precise signal, the any-input age its fallback (see
            // `ObservedBrightness` for why both).
            let mediaKeyAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: systemDefinedEventType)
            let inputAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
            let value = (userInfo as NSDictionary?)?["value"] as? Float
            let source = Unmanaged<BrightnessSource>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { source.changed(value, mediaKeyAge: mediaKeyAge, inputAge: inputAge) }
            }
        }) == 0
    }

    func stop() {
        guard registered, let symbol = dlsym(DisplayBrightness.handle, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return }
        _ = unsafeBitCast(symbol, to: Unregister.self)(display, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        registered = false
    }

    func refreshAvailability() {
        let available = DisplayBrightness.isAvailable
        guard available != isAvailable else { return }
        isAvailable = available
        onAvailabilityChange?(available)
    }

    private var recency = ObservedBrightness()

    private func changed(_ value: Float?, mediaKeyAge: TimeInterval, inputAge: TimeInterval) {
        guard let value else { return }
        defer { lastValue = value }
        if let lastValue, abs(lastValue - value) < 0.001 { return }
        // Automatic changes (ambient light, dimming before sleep, the ramp after unlock) come
        // with no key press; only a change right after one is the user's. A heuristic: an
        // automatic change within a second of another media key still shows (see `ObservedBrightness`).
        guard recency.showsHUD(mediaKeyAge: mediaKeyAge, inputAge: inputAge) else { return }
        host?.hud(HUDState(kind: .brightness, level: Double(value)))
    }
}

/// Applies the volume and brightness keys Lilt took, as macOS would. Runs only on the key
/// tap's thread, inside its callback, never on main. Every press reads what it needs, plans its
/// writes (`KeyPlan`) and applies them all or none (`AllOrNothing`); nil means a read or write
/// failed, and the tap returns the key to macOS unchanged.
final class LevelKeys: @unchecked Sendable {
    private var stretches = 0

    func press(_ key: MediaKey, steps: Int) -> HUDState? {
        key.isVolume ? volume(key, steps: steps) : brightness(key, steps: steps)
    }

    private func volume(_ key: MediaKey, steps: Int) -> HUDState? {
        guard let device = OutputDevice.defaultOutput() else { return nil }
        // The master alone, or each settable channel; every one of them, or none.
        let elements = device.volumeElements()
        let readings = elements.compactMap { element in device.scalar(element).map { ChannelReading(element: element, level: Double($0)) } }
        let complete = readings.count == elements.count ? readings : []
        let mute: MuteReading = !device.has(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain) ? .unsupported
            : device.mute().map(MuteReading.known) ?? .unreadable
        guard let plan = KeyPlan.volume(key, readings: key == .mute ? readings : complete, mute: mute,
                                        muteSettable: device.isSettable(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                                        steps: steps),
              AllOrNothing.perform(plan.writes, write: { control, value in
                  switch control {
                  case .volume(let element): device.setScalar(element, Float(value))
                  case .mute: device.setMute(value >= 0.5)
                  case .brightness: false
                  }
              }) else { return nil }
        return HUDState(kind: .volume, level: plan.level, isMuted: plan.isMuted, target: device.name(), stretch: stretch(plan))
    }

    private func brightness(_ key: MediaKey, steps: Int) -> HUDState? {
        guard let display = DisplayBrightness.builtInDisplay(),
              let plan = KeyPlan.brightness(key, level: DisplayBrightness.get(display).map(Double.init), steps: steps),
              AllOrNothing.perform(plan.writes, write: { _, value in DisplayBrightness.set(display, Float(value)) }) else { return nil }
        return HUDState(kind: .brightness, level: plan.level, stretch: stretch(plan))
    }

    private func stretch(_ plan: KeyPlan) -> HUDStretch? {
        guard let direction = plan.stretch else { return nil }
        stretches += 1
        return HUDStretch(direction: direction, serial: stretches)
    }
}
