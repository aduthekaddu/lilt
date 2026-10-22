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
    /// Off in Settings: no moments are announced, and one on screen leaves.
    var isEnabled = true {
        didSet { if !isEnabled { host?.end(Self.activityID) } }
    }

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
        guard isEnabled, let event = BatteryEvents.event(from: previous, to: current) else { return }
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
    /// False once stopped: a Core Audio callback already queued on the main thread then does nothing,
    /// so it cannot attach listeners again or show a HUD with the setting off.
    private var isRunning = false
    /// The output as the key tap needs it: its device, name and what it lets Lilt set. Read when
    /// the device is attached and whenever it reports a change; nil while stopped, so the key
    /// tap leaves volume keys to macOS with the HUD switch off.
    private(set) var keyOutput: MediaKeySnapshot.Output?
    var onKeyOutputChange: ((MediaKeySnapshot.Output?) -> Void)?
    private var deviceName: String?
    /// Where the listener posts each value it observes for the key tap, from Core Audio's queue.
    nonisolated let observations: ObservationInbox

    init(observations: ObservationInbox = ObservationInbox()) {
        self.observations = observations
    }

    func start(_ host: ActivityHost) {
        // Before this listener. A listener added first would pin notifications to the main run loop.
        AudioDevices.useHardwareNotificationThread()
        self.host = host
        guard !isRunning else { return }
        isRunning = true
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
        isRunning = false
        detach()
        refreshControls()
        if let deviceListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, deviceListener)
        }
        deviceListener = nil
    }

    private func attachToDefaultDevice() {
        guard isRunning else { return }
        detach()
        guard let device = OutputDevice.defaultOutput() else { return }
        self.device = device
        deviceName = device.name()
        refreshControls()
        lastLevel = device.volume()
        lastMuted = device.mute()
        let inbox = observations
        let listener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            // Read here, on Core Audio's queue, as each change is reported: the key tap resolves
            // its pending writes from these (see `PendingIntent`). Only while a tap runs.
            if inbox.isCollecting {
                for index in 0..<Int(count) {
                    let address = addresses[index]
                    // Stamped just before the read, so a value is never dated after it was sampled.
                    let time = ProcessInfo.processInfo.systemUptime
                    if address.mSelector == kAudioDevicePropertyVolumeScalar, let level = device.scalar(address.mElement) {
                        inbox.post(LevelObservation(.output, device: device.id, .level(element: address.mElement, Double(level)), time: time))
                    } else if address.mSelector == kAudioDevicePropertyMute, let muted = device.mute() {
                        inbox.post(LevelObservation(.output, device: device.id, .mute(muted), time: time))
                    }
                }
            }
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

    /// Nothing is reported while stopped, so the key tap passes volume keys with the HUD switch off.
    private func refreshControls() {
        var next: MediaKeySnapshot.Output?
        if isRunning, let device {
            next = MediaKeySnapshot.Output(device: device.id, name: deviceName, elements: device.volumeElements(),
                                           hasMute: device.has(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                                           muteSettable: device.isSettable(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain))
        }
        guard next != keyOutput else { return }
        keyOutput = next
        onKeyOutputChange?(next)
    }

    private func volumeChanged() {
        guard isRunning else { return }
        refreshControls()
        guard let device, let level = device.volume() else { return }
        let muted = device.mute() ?? false
        defer {
            lastLevel = level
            lastMuted = muted
        }
        // Core Audio reports each channel separately; only announce a real change.
        if let lastLevel, abs(lastLevel - level) < 0.001, lastMuted == muted { return }
        host?.hud(HUDState(kind: .volume, level: Double(level), isMuted: muted, target: deviceName))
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
    /// False once stopped, so a change already queued on the main thread shows no HUD.
    private var isRunning = false
    /// The display the key tap may change: the built-in one while running, if its brightness can
    /// be read and set. Read on start, on stop and when displays change.
    private(set) var keyDisplay: CGDirectDisplayID?
    var onKeyDisplayChange: ((CGDirectDisplayID?) -> Void)?
    /// When the key tap last passed a brightness key to macOS, shared with the tap's thread.
    nonisolated let keyPasses: BrightnessKeyPasses
    /// Where the DisplayServices callback posts each value it reports for the key tap.
    nonisolated let observations: ObservationInbox

    init(keyPasses: BrightnessKeyPasses = BrightnessKeyPasses(), observations: ObservationInbox = ObservationInbox()) {
        self.keyPasses = keyPasses
        self.observations = observations
    }

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        isRunning = true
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
            let tap = source.keyPasses.read()
            let time = ProcessInfo.processInfo.systemUptime
            // For the key tap, sample the brightness now rather than trust the notification's value,
            // which was taken at some earlier moment: the observation's time must be its sample's.
            if source.observations.isCollecting, let display = DisplayBrightness.builtInDisplay(),
               let sampled = DisplayBrightness.get(display) {
                source.observations.post(LevelObservation(.brightness, device: display, .level(element: 0, Double(sampled)), time: time))
            }
            let sample = ObservedChange(mediaKeyAge: mediaKeyAge, inputAge: inputAge, time: time,
                                        tapRunning: tap.running, lastPassedKey: tap.lastPass)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { source.changed(value, sample) }
            }
        }) == 0
    }

    func stop() {
        isRunning = false
        refreshAvailability()
        guard registered, let symbol = dlsym(DisplayBrightness.handle, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return }
        _ = unsafeBitCast(symbol, to: Unregister.self)(display, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        registered = false
    }

    func refreshAvailability() {
        let display = isRunning && DisplayBrightness.isAvailable ? DisplayBrightness.builtInDisplay() : nil
        guard display != keyDisplay else { return }
        keyDisplay = display
        onKeyDisplayChange?(display)
    }

    private var recency = ObservedBrightness()

    /// What DisplayServices' callback sampled when it reported a change.
    private struct ObservedChange {
        let mediaKeyAge: TimeInterval
        let inputAge: TimeInterval
        let time: TimeInterval
        let tapRunning: Bool
        let lastPassedKey: TimeInterval?
    }

    private func changed(_ value: Float?, _ sample: ObservedChange) {
        guard isRunning, let value else { return }
        defer { lastValue = value }
        if let lastValue, abs(lastValue - value) < 0.001 { return }
        // Automatic changes (ambient light, dimming before sleep, the ramp after unlock) come
        // with no key press; only a change right after one is the user's.
        if sample.tapRunning {
            // The tap sees each key: only a brightness key it passed to macOS counts. Keys Lilt
            // applied already showed their HUD. Residual: an ambient change inside the second
            // after a passed brightness key still shows a HUD.
            guard ObservedBrightness.tapAllows(changeAt: sample.time, lastPassedKey: sample.lastPassedKey) else { return }
        } else {
            // A heuristic: an automatic change within a second of another media key still shows
            // (see `ObservedBrightness`).
            guard recency.showsHUD(mediaKeyAge: sample.mediaKeyAge, inputAge: sample.inputAge) else { return }
        }
        host?.hud(HUDState(kind: .brightness, level: Double(value)))
    }
}

/// Applies the volume and brightness keys Lilt took, as macOS would. One per tap session, used
/// only on the tap's thread, inside its callback. Each press reads what it needs, reconciles the
/// reading with what Lilt asked for (`PendingIntent`, resolved by what the listeners observed),
/// plans its writes (`KeyPlan`), checks the default output is still the snapshot's device, and
/// submits the writes in order; there is no undo (`WriteOutcome`). The output's name
/// and capabilities come from the snapshot.
final class LevelKeys {
    private var output = LevelKeyPlanner()
    private var brightness = LevelKeyPlanner()
    private var stretches = 0

    /// The tap's clock (system uptime), the one observations are stamped with.
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// A value a listener observed, drained from the inbox before the next key.
    func observe(_ observation: LevelObservation) {
        switch observation.control {
        case .output: output.observe(observation)
        case .brightness: brightness.observe(observation)
        }
    }

    /// Takes no transaction time: every read and setter is timed where it happens.
    func press(_ key: MediaKey, steps: Int, snapshot: MediaKeySnapshot) -> KeyTransaction<HUDState>.Result {
        if key.isVolume {
            guard let output = snapshot.output else { return .unchanged }
            return volume(key, steps: steps, output: output)
        }
        guard let display = snapshot.brightnessDisplay else { return .unchanged }
        return brightness(key, steps: steps, display: display)
    }

    /// Every read and every setter is timed immediately before it: those times, not the
    /// transaction's start, decide which listener samples are older than what the press saw.
    private func volume(_ key: MediaKey, steps: Int, output: MediaKeySnapshot.Output) -> KeyTransaction<HUDState>.Result {
        let device = OutputDevice(id: output.device)
        var readTimes: [TimeInterval] = []
        let levels = output.elements.map { element -> Double? in
            readTimes.append(Self.now)
            return device.scalar(element).map(Double.init)
        }
        let muteReadTime = Self.now
        let mute: MuteReading = output.hasMute ? device.mute().map(MuteReading.known) ?? .unreadable : .unsupported
        let press = self.output.volume(key, device: output.device, elements: output.elements, levels: levels, readTimes: readTimes,
                                       mute: mute, muteReadTime: muteReadTime, muteSettable: output.muteSettable, steps: steps)
        // One property read, after the reads and immediately before the first setter: the default
        // output may have moved before main's listener ran, even while this press was reading.
        guard OutputDevice.defaultOutput()?.id == output.device else {
            self.output.reset()
            return .outputChanged
        }
        guard let press else { return .unchanged }
        let plan = press.plan
        var setterTimes: [TimeInterval] = []
        let outcome = WriteOutcome.perform(plan.writes) { control, value in
            setterTimes.append(Self.now)
            switch control {
            case .volume(let element): return device.setScalar(element, Float(value))
            case .mute: return device.setMute(value >= 0.5)
            case .brightness: return false
            }
        }
        switch outcome {
        case .applied:
            // Only the setters this press called: a mute-only press leaves the channels alone.
            self.output.applied(press, setterTimes: setterTimes)
            return .applied(HUDState(kind: .volume, level: plan.level, isMuted: plan.isMuted, target: output.name, stretch: stretch(plan)))
        case .uncertain:
            self.output.reset()
            let level = device.volume()
            return .uncertain(level.map { HUDState(kind: .volume, level: Double($0), isMuted: device.mute() ?? false, target: output.name) })
        }
    }

    private func brightness(_ key: MediaKey, steps: Int, display: CGDirectDisplayID) -> KeyTransaction<HUDState>.Result {
        let readTime = Self.now
        let read = DisplayBrightness.get(display).map(Double.init)
        guard let press = brightness.brightness(key, display: display, level: read, readTime: readTime, steps: steps) else { return .unchanged }
        let plan = press.plan
        var setterTimes: [TimeInterval] = []
        let outcome = WriteOutcome.perform(plan.writes) { _, value in
            setterTimes.append(Self.now)
            return DisplayBrightness.set(display, Float(value))
        }
        switch outcome {
        case .applied:
            brightness.applied(press, setterTimes: setterTimes)
            return .applied(HUDState(kind: .brightness, level: plan.level, stretch: stretch(plan)))
        case .uncertain:
            brightness.reset()
            return .uncertain(DisplayBrightness.get(display).map { HUDState(kind: .brightness, level: Double($0)) })
        }
    }

    private func stretch(_ plan: KeyPlan) -> HUDStretch? {
        guard let direction = plan.stretch else { return nil }
        stretches += 1
        return HUDStretch(direction: direction, serial: stretches)
    }
}

/// Announces removable and external drives as they mount, with an Eject button. Event-driven:
/// NSWorkspace posts mount and unmount notifications, so nothing runs in between.
@MainActor
final class DriveSource: ActivitySource, ActionHandling {
    static let source = "drives"
    private var host: ActivityHost?
    private var observers: [NSObjectProtocol] = []
    /// Drives with an activity, by mount path.
    private var drives: [String: (volume: VolumeFacts, stage: Drives.Stage)] = [:]
    /// Mounts whose facts are being read, so a late read for a volume already gone is dropped.
    private var mounts = DriveMounts()
    /// False once stopped. A notification or read already queued on the main thread checks it
    /// first, so nothing it does outlives the Drives setting being turned off.
    private var isRunning = false

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        isRunning = true
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { self?.mounted(url) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { self?.unmounted(url) }
        })
    }

    func stop() {
        isRunning = false
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        mounts.reset()
        for path in drives.keys { host?.end(Drives.activityID(for: path)) }
        drives.removeAll()
    }

    func perform(_ action: String, on id: ActivityID) {
        guard isRunning, action == Drives.ejectAction.id, let path = path(of: id), let drive = drives[path] else { return }
        switch drive.stage {
        case .connected, .failed: break
        case .ejecting, .ejected: return
        }
        drives[path]?.stage = .ejecting
        publish(path, alert: false)
        let url = URL(fileURLWithPath: path, isDirectory: true)
        // Ejecting waits for the disk to flush and spin down; it must never hold the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: String?
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ejectFinished(path, failure: failure) } }
        }
    }

    func dismiss(_ id: ActivityID) {
        host?.end(id)
    }

    private func path(of id: ActivityID) -> String? {
        drives.keys.first { Drives.activityID(for: $0) == id }
    }

    private func mounted(_ url: URL) {
        guard isRunning else { return }
        let path = url.standardizedFileURL.path
        let generation = mounts.mounted(path)
        // Resource reads on a just-mounted disk can take a moment; keep them off the main thread.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let facts = Self.facts(for: url)
            let stillMounted = Self.isMounted(path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.show(facts, at: path, generation: generation, stillMounted: stillMounted) }
            }
        }
    }

    private func show(_ volume: VolumeFacts?, at path: String, generation: UInt64, stillMounted: Bool) {
        guard isRunning, mounts.accepts(path, generation: generation, stillMounted: stillMounted) else { return }
        guard let volume, volume.path == path, Drives.counts(volume) else { return }
        drives[path] = (volume, .connected)
        publish(path, alert: true)
    }

    private func unmounted(_ url: URL) {
        guard isRunning else { return }
        let path = url.standardizedFileURL.path
        mounts.unmounted(path)
        guard let drive = drives[path], Drives.endsOnUnmount(drive.stage) else { return }
        drives[path] = nil
        host?.end(Drives.activityID(for: path))
    }

    private func ejectFinished(_ path: String, failure: String?) {
        guard isRunning, let drive = drives[path], drive.stage == .ejecting else { return }
        if let failure {
            drives[path]?.stage = .failed(failure)
            publish(path, alert: true)
        } else {
            drives[path]?.stage = .ejected
            publish(path, alert: true)
            // The "Ejected" activity expires on its own; the drive is gone.
            drives[path] = nil
        }
    }

    /// Each change restarts the activity's expiry, so it leaves `Drives.linger` after it last changed.
    private func publish(_ path: String, alert: Bool) {
        guard let drive = drives[path] else { return }
        let now = Date()
        host?.upsert(Activity(id: Drives.activityID(for: path), source: Self.source, priority: .active,
                              content: .generic(Drives.content(for: drive.volume, stage: drive.stage)),
                              startedAt: now, expiresAt: now.addingTimeInterval(Drives.linger)), alert: alert)
    }

    /// How the volume is mounted, from `statfs`, which needs no permission.
    nonisolated private static func mountInfo(_ path: String) -> (isSnapshot: Bool, from: String?) {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return (false, nil) }
        let from = withUnsafeBytes(of: info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (info.f_flags & UInt32(MNT_SNAPSHOT) != 0, from.isEmpty ? nil : from)
    }

    nonisolated private static func isMounted(_ path: String) -> Bool {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return volumes.contains { $0.standardizedFileURL.path == path }
    }

    nonisolated private static func facts(for url: URL) -> VolumeFacts? {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeIsRootFileSystemKey, .volumeIsInternalKey, .volumeIsRemovableKey,
            .volumeIsEjectableKey, .volumeIsLocalKey, .volumeIsBrowsableKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let available = values.volumeAvailableCapacity.map(Int64.init)
        let mount = mountInfo(url.path)
        return VolumeFacts(path: url.standardizedFileURL.path,
                           name: values.volumeLocalizedName ?? url.lastPathComponent,
                           isRootFileSystem: values.volumeIsRootFileSystem ?? false,
                           isInternal: values.volumeIsInternal,
                           isRemovable: values.volumeIsRemovable ?? false,
                           isEjectable: values.volumeIsEjectable ?? false,
                           isLocal: values.volumeIsLocal ?? true,
                           isBrowsable: values.volumeIsBrowsable ?? false,
                           totalBytes: values.volumeTotalCapacity.map(Int64.init),
                           availableBytes: available,
                           isSnapshot: mount.isSnapshot,
                           mountedFrom: mount.from)
    }
}

/// Peeks when the default output route changes: AirPods connecting, a display taking over,
/// a choice in Control Center, headphones on the built-in jack. Listeners call back on change only.
@MainActor
final class AudioOutputSource: ActivitySource {
    private var host: ActivityHost?
    private let queue = DispatchQueue(label: "dev.lilt.audio-output")
    private var listener: AudioObjectPropertyListenerBlock?
    /// Name and data-source listener on the current output device. The same device id can rename
    /// itself, from speakers to headphones, without a new default device.
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var watchedDevice: AudioObjectID?
    /// The last route we observed. Nil until the first reading, which is the launch route and does not peek.
    private var route: AudioRoute?
    /// A device the output menu just wrote. The matching notification does not peek. Cleared when
    /// that device is observed, when a different route arrives, or on the next turn if the write never landed.
    private var pendingChoice: AudioObjectID?
    private var retryQueued = false
    private let peekDuration: TimeInterval
    /// False once stopped, so a change already queued on the main thread does not peek.
    private var isRunning = false

    init(peekDuration: TimeInterval) {
        self.peekDuration = peekDuration
    }

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        AudioDevices.useHardwareNotificationThread()
        // Seed before listening, so the device already current at launch does not peek.
        rememberCurrentDevice()
        isRunning = true
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.publish(allowRetry: true) } }
        }
        self.listener = listener
        var address = AudioDevices.defaultOutputAddress
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) == noErr else {
            isRunning = false
            self.listener = nil
            unwatch()
            route = nil
            return
        }
    }

    func stop() {
        isRunning = false
        pendingChoice = nil
        retryQueued = false
        if let listener {
            var address = AudioDevices.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        }
        listener = nil
        unwatch()
        route = nil
        host?.end(AudioOutputChange.activityID)
    }

    /// The picker in the open island. The menu already shows the choice, so the resulting change does not peek.
    func select(_ id: AudioObjectID) {
        guard isRunning, id != 0 else { return }
        pendingChoice = id
        guard AudioDevices.setDefaultOutput(id) else {
            pendingChoice = nil
            return
        }
        publish(allowRetry: false)
        let chosen = id
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                // The write never became the default. A later switch to this device should still peek.
                guard let self, self.pendingChoice == chosen, AudioDevices.defaultOutput() != chosen else { return }
                self.pendingChoice = nil
            }
        }
    }

    private func rememberCurrentDevice() {
        guard let id = AudioDevices.defaultOutput(), let device = AudioDevices.device(id) else {
            route = nil
            rewatch(nil)
            return
        }
        route = device.route
        rewatch(id)
    }

    /// Read the default output and peek when `AudioOutputChange.decision` says to.
    /// One change can be reported before the new device is readable, so a miss may look once more.
    private func publish(allowRetry: Bool) {
        guard isRunning else { return }
        guard let id = AudioDevices.defaultOutput(), let device = AudioDevices.device(id) else {
            if allowRetry { scheduleRetry() }
            return
        }
        let current = device.route
        let ownChoice = pendingChoice == id
        if ownChoice || (pendingChoice != nil && route != current) {
            pendingChoice = nil
        }
        let previous = route
        route = current
        rewatch(id)
        if let content = AudioOutputChange.decision(previous: previous, current: current, fromPicker: ownChoice) {
            let now = Date()
            // Like battery moments, it leaves just before its peek would end.
            host?.upsert(Activity(id: AudioOutputChange.activityID, source: "audio", priority: .ambient,
                                  content: .generic(content),
                                  startedAt: now, expiresAt: now.addingTimeInterval(max(1, peekDuration - 0.05))), alert: true)
            return
        }
        // A notification that still reads as the route we already have may have arrived early.
        if allowRetry, !ownChoice, previous == current { scheduleRetry() }
    }

    private func scheduleRetry() {
        guard !retryQueued else { return }
        retryQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retryQueued = false
                self.publish(allowRetry: false)
            }
        }
    }

    private func rewatch(_ id: AudioObjectID?) {
        if watchedDevice == id { return }
        unwatch()
        guard let id, id != 0 else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.publish(allowRetry: true) } }
        }
        deviceListener = block
        var dataSource = Self.dataSourceAddress
        var name = Self.nameAddress
        AudioObjectAddPropertyListenerBlock(id, &dataSource, queue, block)
        AudioObjectAddPropertyListenerBlock(id, &name, queue, block)
        watchedDevice = id
    }

    private func unwatch() {
        if let watchedDevice, let deviceListener {
            var dataSource = Self.dataSourceAddress
            var name = Self.nameAddress
            AudioObjectRemovePropertyListenerBlock(watchedDevice, &dataSource, queue, deviceListener)
            AudioObjectRemovePropertyListenerBlock(watchedDevice, &name, queue, deviceListener)
        }
        watchedDevice = nil
        deviceListener = nil
    }

    private static var dataSourceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static var nameAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
