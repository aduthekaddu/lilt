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
    var onLowPowerModeChange: (() -> Void)?
    private var source: CFRunLoopSource?
    private var observer: NSObjectProtocol?
    private let battery: @MainActor () -> PowerSnapshot?
    /// Whether macOS reports the battery's level and its charger. Each report wakes Lilt, so only while something shows
    /// them. Low Power Mode is reported either way.
    var watchesBattery = false {
        didSet {
            guard watchesBattery != oldValue else { return }
            if watchesBattery {
                // What changed while nobody watched is no news.
                if snapshot != nil { snapshot = battery() ?? snapshot }
                watchBattery()
            } else {
                stopWatchingBattery()
            }
        }
    }
    private let lowPowerMode: () -> Bool

    init(battery: @escaping @MainActor () -> PowerSnapshot? = PowerMonitor.read,
         lowPowerMode: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }) {
        self.battery = battery
        self.lowPowerMode = lowPowerMode
    }

    /// A Mac without a battery has Low Power Mode too, and no snapshot.
    var isLowPowerMode: Bool { snapshot?.isLowPowerMode ?? lowPowerMode() }

    func start() {
        observer = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.onLowPowerModeChange?()
            }
        }
        refresh()
    }

    func stop() {
        watchesBattery = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func watchBattery() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    private func stopWatchingBattery() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
    }

    func refresh() {
        guard let current = battery() else { return }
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
    private var events = BatteryEvents()
    private var host: ActivityHost?
    private var peekDuration: TimeInterval

    init(monitor: PowerMonitor, peekDuration: TimeInterval) {
        self.monitor = monitor
        self.peekDuration = peekDuration
    }

    func start(_ host: ActivityHost) {
        self.host = host
        // The level may have recovered while this was off, so every warning is due again.
        events = BatteryEvents()
    }

    /// No moments are announced from here on, and one on screen leaves.
    func stop() {
        host?.end(Self.activityID)
        host = nil
    }

    func powerChanged(from previous: PowerSnapshot?, to current: PowerSnapshot) {
        guard let host, let event = events.event(from: previous, to: current) else { return }
        let now = Date()
        // The announcement leaves just before its peek would end, so nothing lingers in the wings.
        let activity = Activity(id: Self.activityID, source: "battery", priority: BatteryEvents.priority(for: event),
                                content: .battery(BatteryEvents.content(for: current, event: event)),
                                startedAt: now, expiresAt: now.addingTimeInterval(max(1, peekDuration - 0.05)))
        host.upsert(activity, alert: true)
    }
}

/// The default output device's volume and mute, through Core Audio. Not tied to a thread: the
/// volume source reads it as it attaches and where Core Audio reports a change, the key tap on its
/// own thread.
struct OutputDevice {
    let id: AudioObjectID

    /// What the volume source needs of the device, read at one moment.
    struct Reading {
        var controls: MediaKeySnapshot.Output
        var level: Float?
        var isMuted: Bool?
    }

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

    /// True when this output is the Mac's built-in internal speakers in any system language.
    /// External devices (AirPods, USB, HDMI, AirPlay) and wired headphones return false.
    func isBuiltInSpeaker() -> Bool {
        var transportAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                          mScope: kAudioObjectPropertyScopeGlobal,
                                                          mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &transportAddress, 0, nil, &size, &transport) == noErr,
              transport == kAudioDeviceTransportTypeBuiltIn else {
            return false
        }
        var sourceAddress = address(kAudioDevicePropertyDataSource, kAudioObjectPropertyElementMain)
        var dataSource: UInt32 = 0
        var sourceSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(id, &sourceAddress),
           AudioObjectGetPropertyData(id, &sourceAddress, 0, nil, &sourceSize, &dataSource) == noErr {
            let internalSpeakers: UInt32 = 0x6973706B // 'ispk'
            return dataSource == internalSpeakers
        }
        var jackAddress = address(kAudioDevicePropertyJackIsConnected, kAudioObjectPropertyElementMain)
        var jackConnected: UInt32 = 0
        var jackSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(id, &jackAddress),
           AudioObjectGetPropertyData(id, &jackAddress, 0, nil, &jackSize, &jackConnected) == noErr,
           jackConnected != 0 {
            return false
        }
        return true
    }

    /// Target label for the HUD: `nil` for built-in internal speakers regardless of macOS locale.
    func hudTargetName() -> String? {
        isBuiltInSpeaker() ? nil : name()
    }

    /// The level is read last, so it is the newest when it is shown.
    func reading(name: String?) -> Reading {
        let controls = MediaKeySnapshot.Output(device: id, name: name, elements: volumeElements(),
                                               hasMute: has(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                                               muteSettable: isSettable(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain))
        let isMuted = mute()
        return Reading(controls: controls, level: volume(), isMuted: isMuted)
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
    /// Bumped on every detach, a stop included, so a change read before it shows no HUD after it.
    private(set) var attachment: UInt64 = 0
    private let defaultOutput: () -> OutputDevice?
    /// False once stopped, so a change of output already queued on the main thread does not attach
    /// listeners again with the setting off.
    private var isRunning = false
    /// The output as the key tap needs it: its device, name and what it lets Lilt set. Read when
    /// the device is attached and whenever it reports a change; nil while stopped, so the key
    /// tap leaves volume keys to macOS with the HUD switch off.
    private(set) var keyOutput: MediaKeySnapshot.Output?
    var onKeyOutputChange: ((MediaKeySnapshot.Output?) -> Void)?
    /// Where the listener posts each value it observes for the key tap, from Core Audio's queue.
    nonisolated let observations: ObservationInbox

    init(observations: ObservationInbox = ObservationInbox(), defaultOutput: @escaping () -> OutputDevice? = OutputDevice.defaultOutput) {
        self.observations = observations
        self.defaultOutput = defaultOutput
    }

    func start(_ host: ActivityHost) {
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
        guard let device = defaultOutput() else { return }
        self.device = device
        let name = device.hudTargetName(), reading = device.reading(name: name)
        controlsChanged(to: reading.controls)
        lastLevel = reading.level
        lastMuted = reading.isMuted
        let inbox = observations, attachment = attachment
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
            // Each read waits for Core Audio, tens of milliseconds on a busy Mac. The main thread is
            // drawing the HUD, so it gets the result.
            let reading = device.reading(name: name)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.volumeChanged(to: reading, attachment: attachment) } }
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
        attachment &+= 1
        guard let device, let volumeListener else { return }
        for var property in listenedAddresses {
            AudioObjectRemovePropertyListenerBlock(device.id, &property, queue, volumeListener)
        }
        listenedAddresses.removeAll()
        self.device = nil
        controlsChanged(to: nil)
    }

    /// Nothing is reported while stopped, so the key tap passes volume keys with the HUD switch off.
    private func controlsChanged(to next: MediaKeySnapshot.Output?) {
        guard next != keyOutput else { return }
        keyOutput = next
        onKeyOutputChange?(next)
    }

    /// The attached output reported a change. One still on its way here when that output was detached
    /// says nothing about the output now.
    func volumeChanged(to reading: OutputDevice.Reading, attachment: UInt64) {
        guard attachment == self.attachment else { return }
        controlsChanged(to: reading.controls)
        guard let level = reading.level else { return }
        let muted = reading.isMuted ?? false
        defer {
            lastLevel = level
            lastMuted = muted
        }
        // Core Audio reports each channel separately; only announce a real change.
        if let lastLevel, abs(lastLevel - level) < 0.001, lastMuted == muted { return }
        host?.hud(HUDState(kind: .volume, level: Double(level), isMuted: muted, target: reading.controls.name))
    }
}

/// Reports whether an app is fullscreen on the island's display (`Fullscreen`). It re-checks only
/// when the active Space, the frontmost app or the displays change, so it costs nothing in between.
/// Native fullscreen always switches Space; a borderless window resized over the screen in place is
/// noticed at the next of those changes rather than polled for.
@MainActor
final class FullscreenWatcher {
    var onChange: ((Bool) -> Void)?
    private(set) var isFullscreen = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let screenFrame: () -> (frame: CGRect, safeTop: CGFloat)?
    private let windows: (CGWindowListOption) -> [WindowFacts]

    init(windows: @escaping (CGWindowListOption) -> [WindowFacts] = WindowFacts.listed,
         screenFrame: @escaping () -> (frame: CGRect, safeTop: CGFloat)?) {
        self.windows = windows
        self.screenFrame = screenFrame
    }

    private var pending: [DispatchWorkItem] = []

    func start() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [(workspace, NSWorkspace.activeSpaceDidChangeNotification),
                               (workspace, NSWorkspace.didActivateApplicationNotification),
                               (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleEvaluation() }
            }))
        }
        evaluate()
    }

    /// Lets a Space switch finish before looking at windows; repeated notifications coalesce. A Space
    /// chosen in Mission Control has its windows at full size only 0.6 s after the notification, so a
    /// second look follows.
    private func scheduleEvaluation() {
        pending.forEach { $0.cancel() }
        pending = [0.35, 1.2].map { delay in
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.evaluate() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    func stop() {
        pending.forEach { $0.cancel() }
        pending = []
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        if isFullscreen {
            isFullscreen = false
            onChange?(false)
        }
    }

    /// After a wake, when no notification says that the windows are others. Does nothing while stopped.
    func lookAgain() {
        if !observers.isEmpty { evaluate() }
    }

    func evaluate() {
        let fullscreen = isFullscreen(on: screenFrame())
        guard fullscreen != isFullscreen else { return }
        isFullscreen = fullscreen
        onChange?(fullscreen)
    }

    private func isFullscreen(on screen: (frame: CGRect, safeTop: CGFloat)?) -> Bool {
        guard let screen, let primary = NSScreen.screens.first else { return false }
        // CGWindowList uses top-left coordinates anchored at the primary display.
        let display = CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        return Fullscreen.isOn(display, safeTop: Double(screen.safeTop),
                               frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                               windows: windows(.optionOnScreenOnly), everyWindow: windows(.optionAll))
    }
}

private extension WindowFacts {
    static func listed(_ option: CGWindowListOption) -> [WindowFacts] {
        (CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(WindowFacts.init)
    }

    init?(_ entry: [String: Any]) {
        guard let owner = entry[kCGWindowOwnerPID as String] as? Int32, let layer = entry[kCGWindowLayer as String] as? Int,
              let bounds = entry[kCGWindowBounds as String] as? [String: Double],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
        self.init(owner: owner, layer: layer, frame: frame)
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

    @MainActor
    static func displayName(_ display: CGDirectDisplayID) -> String? {
        guard CGDisplayIsBuiltin(display) == 0 else { return nil }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }?.localizedName
    }
}

/// `kCGAnyInputEventType`, which Swift does not import.
private let anyInputEventType = CGEventType(rawValue: ~0)!
/// `NSEvent.EventType.systemDefined` (14), the type brightness and volume keys arrive as.
private let systemDefinedEventType = CGEventType(rawValue: 14)!

/// The displays as the brightness source needs them. Tests replace it.
struct BrightnessDisplays {
    private typealias Register = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback?) -> Int32
    private typealias Unregister = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32

    /// The built-in display while it is online: not with the lid closed and another display attached.
    var builtIn: () -> CGDirectDisplayID? = DisplayBrightness.builtInDisplay
    var main: () -> CGDirectDisplayID = CGMainDisplayID
    /// The display's localized name, used when non-default.
    var name: @MainActor (CGDirectDisplayID) -> String? = DisplayBrightness.displayName
    /// Has DisplayServices call back with each change of the display's brightness. False if it
    /// refused, or its private symbols are missing.
    var register: (CGDirectDisplayID, UnsafeRawPointer, @escaping CFNotificationCallback) -> Bool = { display, observer, callback in
        guard let symbol = dlsym(DisplayBrightness.handle, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return false }
        return unsafeBitCast(symbol, to: Register.self)(display, observer, callback) == 0
    }
    var unregister: (CGDirectDisplayID, UnsafeRawPointer) -> Void = { display, observer in
        guard let symbol = dlsym(DisplayBrightness.handle, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return }
        _ = unsafeBitCast(symbol, to: Unregister.self)(display, observer)
    }
}

/// What DisplayServices calls, on its own thread, with each brightness change. It never says when
/// its last call has ended, which can be after the unregister and after the source is gone, so a
/// relay is never freed. Each watched display gets its own, so a late call for the last display
/// cannot pass for the next one's: one small object each time the watched display changes.
private final class BrightnessRelay: @unchecked Sendable {
    private let keyPasses: BrightnessKeyPasses
    private let observations: ObservationInbox
    /// Main thread only. Nil once the display is no longer watched.
    weak var source: BrightnessSource?

    init(keyPasses: BrightnessKeyPasses, observations: ObservationInbox) {
        self.keyPasses = keyPasses
        self.observations = observations
    }

    /// The relay as DisplayServices is given it.
    var observer: UnsafeRawPointer { UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()) }

    static let callback: CFNotificationCallback = { _, observer, _, _, userInfo in
        guard let observer else { return }
        let relay = Unmanaged<BrightnessRelay>.fromOpaque(observer).takeUnretainedValue()
        relay.changed((userInfo as NSDictionary?)?["value"] as? Float)
    }

    private func changed(_ value: Float?) {
        // Sampled here, not on the main thread: a delay on the way must not age a real press.
        // The media key age is the precise signal, the any-input age its fallback (see
        // `ObservedBrightness` for why both).
        let mediaKeyAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: systemDefinedEventType)
        let inputAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
        let tap = keyPasses.read()
        let time = ProcessInfo.processInfo.systemUptime
        // For the key tap, sample the brightness now rather than trust the notification's value,
        // which was taken at some earlier moment: the observation's time must be its sample's.
        if observations.isCollecting, let display = DisplayBrightness.builtInDisplay(),
           let sampled = DisplayBrightness.get(display) {
            observations.post(LevelObservation(.brightness, device: display, .level(element: 0, Double(sampled)), time: time))
        }
        let sample = BrightnessSource.ObservedChange(mediaKeyAge: mediaKeyAge, inputAge: inputAge, time: time,
                                                     tapRunning: tap.running, lastPassedKey: tap.lastPass)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.source?.changed(value, sample) }
        }
    }
}

/// Shows the brightness HUD when the user changes the built-in display's brightness, through
/// DisplayServices' change notifications. If the private symbols are missing it does nothing.
/// It also tells the key tap whether brightness keys can be taken.
@MainActor
final class BrightnessSource: ActivitySource {
    private let displays: BrightnessDisplays
    private var host: ActivityHost?
    /// The display DisplayServices reports to `relay`: while running the built-in one, or the
    /// main one while no built-in display is online.
    private var watched: (display: CGDirectDisplayID, relay: BrightnessRelay)?
    private let observations: ObservationInbox
    private var lastValue: Float?
    /// False once stopped, so a change already queued on the main thread shows no HUD.
    private var isRunning = false
    /// The display the key tap may change: the built-in one while running, if its brightness can
    /// be read and set. Read on start, on stop and when displays change.
    private(set) var keyDisplay: CGDirectDisplayID?
    private(set) var keyDisplayName: String?
    var onKeyDisplayChange: ((CGDirectDisplayID?, String?) -> Void)?
    /// When the key tap last passed a brightness key to macOS, shared with the tap's thread.
    nonisolated let keyPasses: BrightnessKeyPasses

    /// The DisplayServices callback posts each value it reports to `observations`, for the key tap.
    init(keyPasses: BrightnessKeyPasses = BrightnessKeyPasses(), observations: ObservationInbox = ObservationInbox(),
         displays: BrightnessDisplays = BrightnessDisplays()) {
        self.displays = displays
        self.keyPasses = keyPasses
        self.observations = observations
    }

    deinit {
        if let watched { displays.unregister(watched.display, watched.relay.observer) }
    }

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        isRunning = true
        displaysChanged()
    }

    func stop() {
        isRunning = false
        displaysChanged()
    }

    /// Watches the display to report now. With another display attached, the built-in one goes
    /// when the lid closes and comes back when it opens.
    func displaysChanged() {
        let builtIn = isRunning ? displays.builtIn() : nil
        watch(isRunning ? builtIn ?? displays.main() : nil)
        let display = DisplayBrightness.isAvailable ? builtIn : nil
        let name = display.flatMap(displays.name)
        guard display != keyDisplay || name != keyDisplayName else { return }
        keyDisplay = display
        keyDisplayName = name
        onKeyDisplayChange?(display, name)
    }

    private func watch(_ display: CGDirectDisplayID?) {
        guard display != watched?.display else { return }
        if let watched {
            displays.unregister(watched.display, watched.relay.observer)
            watched.relay.source = nil
        }
        watched = nil
        lastValue = nil
        guard let display else { return }
        let relay = BrightnessRelay(keyPasses: keyPasses, observations: observations)
        relay.source = self
        guard displays.register(display, relay.observer, BrightnessRelay.callback) else { return }
        _ = Unmanaged.passRetained(relay)
        watched = (display, relay)
    }

    private var recency = ObservedBrightness()

    /// What DisplayServices' callback sampled when it reported a change.
    fileprivate struct ObservedChange {
        let mediaKeyAge: TimeInterval
        let inputAge: TimeInterval
        let time: TimeInterval
        let tapRunning: Bool
        let lastPassedKey: TimeInterval?
    }

    fileprivate func changed(_ value: Float?, _ sample: ObservedChange) {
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
        let target = watched.flatMap { displays.name($0.display) }
        host?.hud(HUDState(kind: .brightness, level: Double(value), target: target))
    }
}

/// Private CoreBrightness keyboard backlight bridge. Dynamically loaded with `dlopen` and checked
/// against exact Objective-C method type encodings before dispatch so an ABI change degrades safely.
@objc private protocol KeyboardBrightnessClientMethods {
    func copyKeyboardBacklightIDs() -> [NSNumber]?
    @objc(isKeyboardBuiltIn:) func isKeyboardBuiltIn(_ id: UInt64) -> Bool
    @objc(brightnessForKeyboard:) func brightness(forKeyboard id: UInt64) -> Float
    @objc(setBrightness:forKeyboard:) func setBrightness(_ value: Float, forKeyboard id: UInt64) -> Bool
    @objc(registerNotificationForKeys:keyboardID:block:)
    func registerNotification(forKeys keys: [String], keyboardID: UInt64, block: @escaping (Any?) -> Void)
    @objc(unregisterKeyboardNotificationBlock) func unregisterKeyboardNotificationBlock()
}

enum KeyboardBacklight {
    private static let handle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LOCAL | RTLD_LAZY)
    private static let lock = NSLock()

    private static let clientType: NSObject.Type? = {
        guard handle != nil, let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        #if arch(x86_64)
        let boolEncoding = "c"
        #else
        let boolEncoding = "B"
        #endif
        let signatures = [
            "copyKeyboardBacklightIDs": "@@:",
            "isKeyboardBuiltIn:": "\(boolEncoding)@:Q",
            "brightnessForKeyboard:": "f@:Q",
            "setBrightness:forKeyboard:": "\(boolEncoding)@:fQ",
            "registerNotificationForKeys:keyboardID:block:": "v@:@Q@?",
            "unregisterKeyboardNotificationBlock": "v@:",
        ]
        for (selector, expected) in signatures {
            guard let method = class_getInstanceMethod(type, NSSelectorFromString(selector)),
                  let raw = method_getTypeEncoding(method),
                  String(cString: raw).filter({ !$0.isNumber }) == expected else { return nil }
        }
        return type
    }()

    private static func makeClient() -> KeyboardBrightnessClientMethods? {
        guard let type = clientType else { return nil }
        let object: AnyObject = type.init()
        return unsafeBitCast(object, to: KeyboardBrightnessClientMethods.self)
    }

    /// Dedicated client for thread-safe synchronous reads and writes from the key tap and main thread.
    private static let sharedClient: KeyboardBrightnessClientMethods? = makeClient()

    static func builtInKeyboard() -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard let client = sharedClient, let ids = client.copyKeyboardBacklightIDs() else { return nil }
        return ids.map(\.uint64Value).first { client.isKeyboardBuiltIn($0) }
    }

    static func get(_ keyboard: UInt64) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard let client = sharedClient else { return nil }
        let value = client.brightness(forKeyboard: keyboard)
        guard value.isFinite else { return nil }
        return min(1, max(0, value))
    }

    static func set(_ keyboard: UInt64, _ value: Float) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let client = sharedClient else { return false }
        return client.setBrightness(min(1, max(0, value)), forKeyboard: keyboard)
    }

    /// Registers an event-driven listener for keyboard backlight changes and returns a teardown closure.
    static func register(_ keyboard: UInt64, onChange: @escaping @Sendable (Float?) -> Void) -> (() -> Void)? {
        guard let client = makeClient() else { return nil }
        client.registerNotification(forKeys: ["KeyboardBacklightBrightness"], keyboardID: keyboard) { _ in
            onChange(Self.get(keyboard))
        }
        return {
            client.unregisterKeyboardNotificationBlock()
        }
    }
}

/// Keyboard backlight hardware interface as `KeyboardBrightnessSource` needs it. Tests replace it.
struct KeyboardBacklights {
    var builtIn: () -> UInt64? = KeyboardBacklight.builtInKeyboard
    var read: @Sendable (UInt64) -> Float? = { KeyboardBacklight.get($0) }
    var register: (UInt64, @escaping @Sendable (Float?) -> Void) -> (() -> Void)? = KeyboardBacklight.register
}

/// Shows the keyboard backlight HUD when the user changes keyboard illumination, via CoreBrightness
/// event notifications. Zero polling timers; does nothing on Macs without a backlit keyboard.
@MainActor
final class KeyboardBrightnessSource: ActivitySource {
    private let backlights: KeyboardBacklights
    private var host: ActivityHost?
    private var watched: (keyboard: UInt64, cancel: () -> Void, generation: UInt64)?
    private var generation: UInt64 = 0
    private let observations: ObservationInbox
    private var lastValue: Float?
    private var isRunning = false
    /// Built-in keyboard identifier available to the key tap while running.
    private(set) var keyKeyboard: UInt64?
    var onKeyKeyboardChange: ((UInt64?) -> Void)?
    /// When the key tap last passed a keyboard brightness key to macOS, shared with the tap's thread.
    nonisolated let keyPasses: BrightnessKeyPasses

    init(keyPasses: BrightnessKeyPasses = BrightnessKeyPasses(), observations: ObservationInbox = ObservationInbox(),
         backlights: KeyboardBacklights = KeyboardBacklights()) {
        self.backlights = backlights
        self.keyPasses = keyPasses
        self.observations = observations
    }

    deinit {
        watched?.cancel()
    }

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        isRunning = true
        refresh()
    }

    func stop() {
        isRunning = false
        refresh()
    }

    func refresh() {
        let keyboard = isRunning ? backlights.builtIn() : nil
        watch(keyboard)
        let keyTarget = keyboard.flatMap { backlights.read($0) != nil ? $0 : nil }
        guard keyTarget != keyKeyboard else { return }
        keyKeyboard = keyTarget
        onKeyKeyboardChange?(keyTarget)
    }

    private func watch(_ keyboard: UInt64?) {
        guard keyboard != watched?.keyboard else { return }
        watched?.cancel()
        watched = nil
        lastValue = nil
        generation &+= 1
        guard let keyboard else { return }
        let currentGeneration = generation
        let keyPasses = self.keyPasses
        let observations = self.observations
        let read = backlights.read
        let deviceID = UInt32(truncatingIfNeeded: keyboard)
        guard let cancel = backlights.register(keyboard, { [weak self] reported in
            let mediaKeyAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: systemDefinedEventType)
            let inputAge = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
            let tap = keyPasses.read()
            let time = ProcessInfo.processInfo.systemUptime
            let sampled = reported ?? read(keyboard)
            if observations.isCollecting, let sampled {
                observations.post(LevelObservation(.keyboardBrightness, device: deviceID, .level(element: 0, Double(sampled)), time: time))
            }
            let sample = BrightnessSource.ObservedChange(mediaKeyAge: mediaKeyAge, inputAge: inputAge, time: time,
                                                         tapRunning: tap.running, lastPassedKey: tap.lastPass)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.changed(sampled, sample, generation: currentGeneration) }
            }
        }) else { return }
        watched = (keyboard, cancel, currentGeneration)
    }

    private var recency = ObservedBrightness()

    fileprivate func changed(_ value: Float?, _ sample: BrightnessSource.ObservedChange, generation: UInt64) {
        guard isRunning, watched?.generation == generation, let value else { return }
        defer { lastValue = value }
        if let lastValue, abs(lastValue - value) < 0.001 { return }
        if sample.tapRunning {
            guard ObservedBrightness.tapAllows(changeAt: sample.time, lastPassedKey: sample.lastPassedKey) else { return }
        } else {
            guard recency.showsHUD(mediaKeyAge: sample.mediaKeyAge, inputAge: sample.inputAge) else { return }
        }
        host?.hud(HUDState(kind: .keyboardBrightness, level: Double(value)))
    }
}

/// Applies the volume, display brightness, and keyboard brightness keys Lilt took, as macOS would.
/// One per tap session, used only on the tap's thread, inside its callback. Each press reads what
/// it needs, reconciles the reading with what Lilt asked for (`PendingIntent`, resolved by what the
/// listeners observed), plans its writes (`KeyPlan`), checks the default output is still the
/// snapshot's device, and submits the writes in order; there is no undo (`WriteOutcome`).
final class LevelKeys: MediaKeyApplying {
    private var output = LevelKeyPlanner()
    private var brightness = LevelKeyPlanner()
    private var keyboard = LevelKeyPlanner()
    private var stretches = 0

    /// The tap's clock (system uptime), the one observations are stamped with.
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func observe(_ observation: LevelObservation) {
        switch observation.control {
        case .output: output.observe(observation)
        case .brightness: brightness.observe(observation)
        case .keyboardBrightness: keyboard.observe(observation)
        }
    }

    /// Takes no transaction time: every read and setter is timed where it happens.
    func press(_ key: MediaKey, steps: Int, snapshot: MediaKeySnapshot) -> KeyTransaction<HUDState>.Result {
        switch key.control {
        case .output:
            guard let output = snapshot.output else { return .unchanged }
            return volume(key, steps: steps, output: output)
        case .brightness:
            guard let display = snapshot.brightnessDisplay else { return .unchanged }
            return brightness(key, steps: steps, display: display, name: snapshot.brightnessDisplayName)
        case .keyboardBrightness:
            guard let keyboardID = snapshot.keyboardBrightnessID else { return .unchanged }
            return keyboardBrightness(key, steps: steps, keyboard: keyboardID)
        }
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
            case .brightness, .keyboardBrightness: return false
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

    private func brightness(_ key: MediaKey, steps: Int, display: CGDirectDisplayID, name: String?) -> KeyTransaction<HUDState>.Result {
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
            return .applied(HUDState(kind: .brightness, level: plan.level, target: name, stretch: stretch(plan)))
        case .uncertain:
            brightness.reset()
            return .uncertain(DisplayBrightness.get(display).map { HUDState(kind: .brightness, level: Double($0), target: name) })
        }
    }

    private func keyboardBrightness(_ key: MediaKey, steps: Int, keyboard id: UInt64) -> KeyTransaction<HUDState>.Result {
        let readTime = Self.now
        let read = KeyboardBacklight.get(id).map(Double.init)
        guard let press = keyboard.keyboardBrightness(key, keyboard: id, level: read, readTime: readTime, steps: steps) else { return .unchanged }
        let plan = press.plan
        var setterTimes: [TimeInterval] = []
        let outcome = WriteOutcome.perform(plan.writes) { _, value in
            setterTimes.append(Self.now)
            return KeyboardBacklight.set(id, Float(value))
        }
        switch outcome {
        case .applied:
            keyboard.applied(press, setterTimes: setterTimes)
            return .applied(HUDState(kind: .keyboardBrightness, level: plan.level, stretch: stretch(plan)))
        case .uncertain:
            keyboard.reset()
            return .uncertain(KeyboardBacklight.get(id).map { HUDState(kind: .keyboardBrightness, level: Double($0)) })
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
                try DriveEject.eject(url, uuid: drive.volume.uuid)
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
            .volumeAvailableCapacityKey, .volumeUUIDStringKey,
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
                           mountedFrom: mount.from,
                           uuid: values.volumeUUIDString)
    }
}

/// Peeks when the default output device changes: AirPods connecting, a display taking over,
/// a choice in Control Center. A Core Audio property listener calls back on change only.
@MainActor
final class AudioOutputSource: ActivitySource {
    private var host: ActivityHost?
    private let queue = DispatchQueue(label: "dev.lilt.audio-output")
    private var listener: AudioObjectPropertyListenerBlock?
    private var current: AudioObjectID?
    private let peekDuration: TimeInterval
    /// False once stopped, so a change already queued on the main thread does not peek.
    private var isRunning = false

    init(peekDuration: TimeInterval) {
        self.peekDuration = peekDuration
    }

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        isRunning = true
        current = AudioDevices.defaultOutput()
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.defaultChanged() } }
        }
        var address = AudioDevices.defaultOutputAddress
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) == noErr else { return }
        self.listener = listener
    }

    func stop() {
        isRunning = false
        if let listener {
            var address = AudioDevices.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        }
        listener = nil
        host?.end(AudioOutputChange.activityID)
    }

    /// The picker in the open island: the user already sees the choice, so it does not peek.
    func select(_ id: AudioObjectID) {
        if AudioDevices.setDefaultOutput(id) { current = id }
    }

    private func defaultChanged() {
        // Core Audio may report one change more than once.
        guard isRunning, let id = AudioDevices.defaultOutput(), id != current else { return }
        current = id
        guard let device = AudioDevices.device(id) else { return }
        let now = Date()
        // Like battery moments, it leaves just before its peek would end.
        host?.upsert(Activity(id: AudioOutputChange.activityID, source: "audio", priority: .ambient,
                              content: .generic(AudioOutputChange.content(deviceName: device.name, transport: device.transport)),
                              startedAt: now, expiresAt: now.addingTimeInterval(max(1, peekDuration - 0.05))), alert: true)
    }
}
