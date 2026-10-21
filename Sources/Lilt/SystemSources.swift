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

/// Shows the volume HUD when the default output's volume or mute changes, from any source
/// (keys, Control Center, scripts). Core Audio calls back on change only.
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
    /// False once stopped: a Core Audio callback already queued on the main thread then does nothing,
    /// so it cannot attach listeners again or show a HUD with the setting off.
    private var isRunning = false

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
        guard isRunning, let level = readVolume() else { return }
        let muted = readMute() ?? false
        defer {
            lastLevel = level
            lastMuted = muted
        }
        // Core Audio reports each channel separately; only announce a real change.
        if let lastLevel, abs(lastLevel - level) < 0.001, lastMuted == muted { return }
        host?.hud(HUDState(kind: .volume, level: Double(level), isMuted: muted, target: deviceName()))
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

/// Shows the brightness HUD when the built-in display's brightness changes. Observe-only, through
/// DisplayServices' change notifications; if the private symbol is missing it does nothing.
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
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    func start(_ host: ActivityHost) {
        self.host = host
        guard !isRunning else { return }
        isRunning = true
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
        isRunning = false
        guard registered, let symbol = dlsym(Self.handle, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return }
        _ = unsafeBitCast(symbol, to: Unregister.self)(display, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        registered = false
    }

    private func changed(_ value: Float?) {
        guard isRunning, let value else { return }
        defer { lastValue = value }
        if let lastValue, abs(lastValue - value) < 0.001 { return }
        host?.hud(HUDState(kind: .brightness, level: Double(value)))
    }

    private static func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.first { CGDisplayIsBuiltin($0) != 0 }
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
