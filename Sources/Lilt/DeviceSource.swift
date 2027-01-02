import CoreAudio
import Foundation
import IOKit.ps
import LiltCore

/// Where the source asks about the devices around the Mac. Everything but `start` and `stop` is called on a queue of its
/// own, as each of them asks another process. Tests put answers of their own in its place.
protocol DeviceReading: Sendable {
    /// Calls `onChange` on the main thread whenever macOS has something new, until `stop`.
    @MainActor func start(_ onChange: @escaping @MainActor () -> Void)
    @MainActor func stop()
    /// What is connected now, and where sound goes.
    func look() -> (readings: DeviceReadings, output: UInt32?)
    /// The Bluetooth page of System Information. It takes a fifth of a second and a process of its own.
    func listed() -> [DeviceReadings.Listed]
    /// The listening modes of the headphones that play sound, where macOS tells.
    func listening() -> SystemListening.Reading?
    func listen(_ mode: ListeningMode)
}

/// Tells when a device connects and when its battery runs low, and has a page with the batteries of all of them. What is
/// news is `DeviceLedger`'s to say. macOS tells when something changes, so this costs nothing until then.
@MainActor
final class DeviceSource: ActivitySource {
    static let source = "devices"
    /// macOS tells of one connection in several parts that come right after each other.
    private static let pause = Duration.milliseconds(150)

    private let reader: DeviceReading
    private let peekDuration: TimeInterval
    /// Stands still while the Mac sleeps, as `DeviceLedger` wants it.
    private let clock: () -> TimeInterval
    private let queue = DispatchQueue(label: "dev.lilt.devices", qos: .utility)
    private var host: ActivityHost?
    private var ledger = DeviceLedger()
    private var board = DeviceBoard()
    private var readings = DeviceReadings()
    /// What System Information said last, and the devices it was asked about. Each is asked about once, and again when
    /// its page opens.
    private var listed: [DeviceReadings.Listed] = [], asked: Set<ConnectedDevice.ID> = []
    /// What waits for the pop-up that is up. A low battery also waits for the island to be there: it is said only once, so
    /// not behind a fullscreen film.
    private var waiting: [DeviceBoard.News] = []
    /// The island is hidden, or the Mac sleeps.
    var isHidden = false {
        didSet {
            guard isHidden != oldValue else { return }
            guard isHidden else { return showNext() }
            // A connection is old by then.
            waiting.removeAll { if case .connected = $0 { true } else { false } }
        }
    }
    private var hasLooked = false, isWatched = false
    private var macBattery: DeviceBattery?
    private var nextLook: Task<Void, Never>?, secondLook: Task<Void, Never>?, checkOfListening: Task<Void, Never>?, endOfNews: Task<Void, Never>?

    init(_ reader: DeviceReading = MacDevices(), peekDuration: TimeInterval, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.reader = reader
        self.peekDuration = peekDuration
        self.clock = clock
    }

    func start(_ host: ActivityHost) {
        self.host = host
        reader.start { [weak self] in self?.lookSoon() }
        look()
    }

    func stop() {
        reader.stop()
        for task in [nextLook, secondLook, checkOfListening, endOfNews] { task?.cancel() }
        (nextLook, secondLook, checkOfListening, endOfNews, waiting) = (nil, nil, nil, nil, [])
        (ledger, board, readings, listed, asked, hasLooked) = (DeviceLedger(), DeviceBoard(), DeviceReadings(), [], [], false)
        host?.end(IslandModel.devicesID)
        host = nil
    }

    /// Whether the connection of this sound device gets a pop-up of its own, with its batteries.
    func announces(_ device: AudioObjectID) -> Bool {
        guard host != nil, let sound = AudioDevices.bluetoothOutput(device) else { return false }
        return ledger.announces(sound, at: clock())
    }

    /// The page is in front of somebody, or no longer.
    func setWatched(_ isWatched: Bool) {
        guard isWatched != self.isWatched else { return }
        self.isWatched = isWatched
        guard isWatched, host != nil else { return }
        // Nobody told of what changed on System Information's page.
        asked = []
        look()
    }

    func macChanged(_ battery: PowerSnapshot?) {
        macBattery = battery.map { DeviceBattery(.whole, $0.level, isCharging: $0.isCharging) }
        publish()
    }

    func listen(_ mode: ListeningMode) {
        guard let control = board.listening, control.modes.contains(mode) else { return }
        // It moves at once, and goes back if the headphones did not follow.
        board.listening = ListeningControl(device: control.device, modes: control.modes, current: mode)
        publish()
        queue.async { [reader] in reader.listen(mode) }
        checkOfListening?.cancel()
        checkOfListening = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SystemListening.settling))
            if !Task.isCancelled { self?.look() }
        }
    }

    // MARK: - Looking

    private func lookSoon() {
        guard host != nil, nextLook == nil else { return }
        nextLook = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            // What changes from here on is for the look after this one.
            self?.nextLook = nil
            self?.look()
        }
    }

    private func look() {
        let asksListening = isWatched
        queue.async { [weak self, reader] in
            let (readings, output) = reader.look(), listening = asksListening ? reader.listening() : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(readings, output, listening) } }
        }
    }

    private func take(_ now: DeviceReadings, _ output: UInt32?, _ listening: SystemListening.Reading?) {
        guard host != nil else { return }
        let isFirst = !hasLooked
        hasLooked = true
        readings = now
        readings.listed = listed
        board.output = output
        if isWatched {
            board.listening = listening.flatMap { heard in
                readings.devices.first { $0.output != nil && $0.output == output }.flatMap { ListeningControl(device: $0.id, modes: heard.modes, current: heard.current) }
            }
        }
        decide()
        // `now` is without System Information.
        let lacking = Set(now.devices.filter(\.batteries.isEmpty).map(\.id))
        defer { asked = lacking }
        // At the start nobody waits for the levels.
        guard !isFirst, !lacking.isSubset(of: asked) else { return }
        queue.async { [weak self, reader] in
            let listed = reader.listed()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(listed) } }
        }
    }

    private func take(_ listed: [DeviceReadings.Listed]) {
        guard host != nil else { return }
        self.listed = listed
        readings.listed = listed
        decide()
    }

    /// Shows what was read last, and what about it is news.
    private func decide() {
        let now = clock(), news = ledger.take(readings.devices, at: now)
        board.devices = ledger.devices
        secondLook?.cancel()
        secondLook = ledger.wakeUp.map { at in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.01, at - now)))
                if !Task.isCancelled { self?.decide() }
            }
        }
        // Its device went, and the pop-up with it.
        if board.news != nil, board.fronts.isEmpty { endNews() }
        for news in news {
            switch (news, board.news) {
            // One that comes while another's pop-up is up joins it.
            case (.connected(let ids), .connected(let earlier)?): tell(.connected(earlier + ids))
            // Nobody sees it now, and later it is old.
            case (.connected, _) where isHidden: break
            case (.connected(let ids), _):
                // The same for those that wait.
                let earlier = waiting.firstIndex { if case .connected = $0 { true } else { false } }
                if let earlier, case .connected(let others) = waiting[earlier] { waiting[earlier] = .connected(others + ids) } else { waiting.append(news) }
            case (.low, _): waiting.append(news)
            }
        }
        publish()
        showNext()
    }

    // MARK: - Showing

    /// The next of those that wait, unless its device went meanwhile or its battery was charged.
    private func showNext() {
        guard host != nil, board.news == nil, !isHidden else { return }
        while !waiting.isEmpty {
            let news = waiting.removeFirst()
            let isStillSo = switch news {
            case .connected(let ids): board.devices.contains { ids.contains($0.id) }
            case .low(let id, let part): board.devices.contains { $0.id == id && $0.batteries.contains { $0.part == part && $0.isLow } }
            }
            if isStillSo { return tell(news) }
        }
    }

    private func endNews() {
        endOfNews?.cancel()
        board.news = nil
        publish()
    }

    private func tell(_ news: DeviceBoard.News) {
        board.news = news
        publish(alert: true)
        endOfNews?.cancel()
        endOfNews = Task { [weak self, peekDuration] in
            // Just before the pop-up would end, so nothing lingers in the wings.
            try? await Task.sleep(for: .seconds(max(1, peekDuration - 0.05)))
            guard !Task.isCancelled, let self else { return }
            self.endNews()
            // The island is as it was now, and the next one is an event of its own.
            self.showNext()
        }
    }

    private func publish(alert: Bool = false) {
        guard let host else { return }
        guard !board.devices.isEmpty else { return host.end(IslandModel.devicesID) }
        var board = board
        board.mac = isWatched ? macBattery : nil
        let priority: ActivityPriority = switch board.news {
        case .low: .urgent
        case .connected: .ambient
        case nil: .background
        }
        // Among the last pages, before the vitals.
        let activity = Activity(id: IslandModel.devicesID, source: Self.source, priority: priority, content: .devices(board), startedAt: .distantPast + 2)
        guard alert || host.activity(activity.id) != activity else { return }
        host.upsert(activity, alert: alert)
    }
}

// MARK: - The Mac's own

/// The devices around this Mac.
final class MacDevices: DeviceReading, @unchecked Sendable {
    // These belong to the main thread.
    private var onChange: (@MainActor () -> Void)?
    private var listener: AudioObjectPropertyListenerBlock?
    private let audioQueue = DispatchQueue(label: "dev.lilt.devices.audio")
    private let listeningModes = SystemListening()

    /// What macOS's power management posts when an accessory comes, goes or has another level. The battery page of System
    /// Settings and `pmset -g accps` go by the same.
    private static let notices = ["com.apple.system.accpowersources.attach", "com.apple.system.accpowersources.source", "com.apple.system.accpowersources.timeremaining"]
    private static let audio = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice].map {
        AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    @MainActor func start(_ onChange: @escaping @MainActor () -> Void) {
        guard self.onChange == nil else { return }
        self.onChange = onChange
        let center = CFNotificationCenterGetDarwinNotifyCenter(), me = Unmanaged.passUnretained(self).toOpaque()
        for notice in Self.notices {
            // Darwin's notifications come on the main thread.
            CFNotificationCenterAddObserver(center, me, { _, me, _, _, _ in
                guard let me else { return }
                let devices = Unmanaged<MacDevices>.fromOpaque(me).takeUnretainedValue()
                MainActor.assumeIsolated { devices.onChange?() }
            }, notice as CFString, nil, .deliverImmediately)
        }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onChange?() } }
        }
        for var address in Self.audio { AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, audioQueue, listener) }
        self.listener = listener
    }

    @MainActor func stop() {
        guard onChange != nil else { return }
        onChange = nil
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        if let listener {
            for var address in Self.audio { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, audioQueue, listener) }
        }
        listener = nil
    }

    deinit { CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque()) }

    func look() -> (readings: DeviceReadings, output: UInt32?) {
        (DeviceReadings(accessories: Self.accessories().compactMap(DeviceReadings.Accessory.init), sounds: AudioDevices.bluetoothOutputs()), AudioDevices.defaultOutput())
    }

    func listed() -> [DeviceReadings.Listed] {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "SPBluetoothDataType"]
        (process.standardOutput, process.standardError, process.standardInput) = (output, FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { return [] }
        // Should Bluetooth not answer, the levels stay unknown rather than the queue busy.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return DeviceReadings.listed(in: data)
    }

    func listening() -> SystemListening.Reading? { listeningModes.read() }
    func listen(_ mode: ListeningMode) { listeningModes.set(mode) }

    /// The batteries of everything around the Mac. `IOPSCopyPowerSourcesInfo`, the public one, tells only the Mac's own and
    /// those of a UPS. This one is exported by IOKit without a header, and asks for no permission. Without it there are
    /// no accessories.
    private static let copy: (@convention(c) (Int32) -> Unmanaged<CFTypeRef>?)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Unmanaged<CFTypeRef>?).self)
    }()

    private static func accessories() -> [[String: Any]] {
        // `kIOPSSourceForAccessories`
        guard let info = copy?(4)?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
    }
}

/// How much of the outside the headphones in use let in. macOS has no public way to ask or to set it. AVFoundation has one
/// of its own, which Control Center's relatives go through, and which may say nothing to other apps. So it is asked what it
/// can, with every name checked first, and where it tells of no modes the page has no such control.
final class SystemListening: @unchecked Sendable {
    struct Reading: Equatable, Sendable {
        var modes: [ListeningMode]
        var current: ListeningMode?
    }

    private static let all = "availableBluetoothListeningModes", now = "currentBluetoothListeningMode"
    /// Whose modes these are. Others start with a clean sheet.
    private var owner: String?
    /// How long the headphones have to take a mode.
    static let settling: TimeInterval = 2
    /// What was set last, and when.
    private var wanted: (mode: ListeningMode, since: TimeInterval)?
    /// Modes that were set and did not take. They are offered no more, and with them may go the whole control.
    private var refused: Set<ListeningMode> = []

    private func headphones() -> NSObject? {
        let shared = NSSelectorFromString("sharedSystemAudioContext"), device = NSSelectorFromString("outputDevice")
        guard let kind: AnyObject = NSClassFromString("AVOutputContext"), kind.responds(to: shared),
              let context = kind.perform(shared)?.takeUnretainedValue() as? NSObject, context.responds(to: device),
              let headphones = context.perform(device)?.takeUnretainedValue() as? NSObject,
              headphones.responds(to: NSSelectorFromString(Self.all)), headphones.responds(to: NSSelectorFromString(Self.now)) else { return nil }
        let names = ["deviceID", "name"].compactMap { headphones.responds(to: NSSelectorFromString($0)) ? headphones.value(forKey: $0) as? String : nil }
        if names.first != owner { (owner, wanted, refused) = (names.first, nil, []) }
        return headphones
    }

    func read() -> Reading? {
        guard let headphones = headphones(), let modes = headphones.value(forKey: Self.all) as? [String], !modes.isEmpty else { return nil }
        var current = (headphones.value(forKey: Self.now) as? String).flatMap(ListeningMode.init(system:))
        if let (mode, since) = wanted {
            if current == mode {
                wanted = nil
            } else if ProcessInfo.processInfo.systemUptime - since < Self.settling {
                current = mode
            } else {
                refused.insert(mode)
                wanted = nil
            }
        }
        return Reading(modes: modes.compactMap(ListeningMode.init(system:)).filter { !refused.contains($0) }, current: current)
    }

    func set(_ mode: ListeningMode) {
        guard let headphones = headphones(), headphones.responds(to: NSSelectorFromString("setCurrentBluetoothListeningMode:")),
              let name = (headphones.value(forKey: Self.all) as? [String])?.first(where: { ListeningMode(system: $0) == mode }) else { return }
        headphones.setValue(name, forKey: Self.now)
        wanted = (mode, ProcessInfo.processInfo.systemUptime)
    }
}
