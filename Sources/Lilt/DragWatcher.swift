import AppKit
import LiltCore

extension NSPasteboard {
    /// Whether what is dragged is files, and not a tab, a link or a part of a web page (`DragPayload`).
    var carriesFiles: Bool {
        DragPayload.isFiles(types: (types ?? []).map(\.rawValue), webAddress: string(forType: .URL))
            && canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
}

/// Follows file drags that start in other apps. It listens only to the left button (down,
/// dragged, up) through global monitors, so moving the pointer without a button held never
/// wakes Lilt. A drag counts as a file drag once the drag pasteboard has changed since the
/// button went down and holds file URLs; selecting text or moving windows never does.
@MainActor
final class DragWatcher {
    struct Options: Equatable {
        var shake = true
        var sensitivity: ShakeSensitivity = .medium
        var approach = true
        /// Held during a file drag, this key opens the tray too.
        var trayKey: TrayKey = .none

        var isEnabled: Bool { opensTray || approach }
        var opensTray: Bool { shake || trayKey != .none }
    }

    /// How often the tray's key is looked at during a file drag. No event tells of a key without a permission.
    static let keyLookInterval: TimeInterval = 0.05

    var options = Options() {
        didSet { if options != oldValue { restart() } }
    }

    /// The island's open drop zone in screen coordinates, or nil when there is no island.
    var dropZone: () -> CGRect? = { nil }
    /// A shake or the held key asks for the tray at this point, at most once in a drag.
    var onSummonTray: (CGPoint) -> Void = { _ in }
    /// True when a file drag comes near the drop zone, false when it has moved away.
    var onApproach: (Bool) -> Void = { _ in }
    var onSessionEnded: () -> Void = {}

    /// The keys and mouse buttons held down, the pointer and the time. Tests replace them.
    var heldKeys: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    var pressedButtons: () -> Int = { NSEvent.pressedMouseButtons }
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private struct Session {
        var shake: ShakeDetector
        var keyHold = KeyHold()
        var approach = DragApproach()
        var hasSummonedTray = false
    }

    private var monitors: [Any] = []
    /// The drag pasteboard's change count at mouse down, until this press is known to be a file drag or not.
    private var pressChangeCount: Int?
    private var lastPasteboardCheck: TimeInterval = 0
    private var session: Session?
    private var liveness: Timer?
    private var keyWatch: Timer?

    /// True while a file drag is followed and the watcher, not the island, decides when it has left.
    var decidesDragExit: Bool { session != nil && options.approach }

    func start() {
        guard monitors.isEmpty, options.isEnabled else { return }
        let handler: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        for mask: NSEvent.EventTypeMask in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(monitor) }
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        pressChangeCount = nil
        endSession()
    }

    private func restart() {
        stop()
        start()
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            endSession()
            pressChangeCount = NSPasteboard(name: .drag).changeCount
            lastPasteboardCheck = 0
        case .leftMouseDragged:
            if session == nil, !beginSessionIfFileDrag(at: event.timestamp) { return }
            sample(at: event.timestamp)
        case .leftMouseUp:
            pressChangeCount = nil
            endSession()
        default:
            break
        }
    }

    /// Reads the drag pasteboard at most every 40 ms until this press turns out to be a file drag or not.
    private func beginSessionIfFileDrag(at time: TimeInterval) -> Bool {
        guard let start = pressChangeCount, time - lastPasteboardCheck >= 0.04 else { return false }
        lastPasteboardCheck = time
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != start else { return false }
        pressChangeCount = nil
        guard pasteboard.carriesFiles else { return false }
        beginFileDrag(at: time)
        return true
    }

    /// The press turned out to drag files.
    func beginFileDrag(at time: TimeInterval) {
        session = Session(shake: ShakeDetector(sensitivity: options.sensitivity))
        watchButton()
        watchKey()
        lookAtKey(at: time)
    }

    var isFollowingDrag: Bool { session != nil }
    var isWatchingKey: Bool { keyWatch != nil }

    func sample(at time: TimeInterval) {
        guard session != nil else { return }
        let point = pointer()
        if options.shake, session?.shake.add(DragSample(time: time, x: point.x, y: point.y)) == true {
            summonTray(at: point)
        }
        if options.approach, let zone = dropZone(), let change = session?.approach.update(pointer: point, zone: zone) {
            onApproach(change == .approached)
        }
    }

    /// Looks at the tray's key. It opens the tray once it has been held for `KeyHold.duration`.
    func lookAtKey(at time: TimeInterval) {
        guard let flag = options.trayKey.flag, session != nil else { return }
        // A drop over another app may not tell the monitors that the button came up. A key still held after the drop
        // must not bring a tray for a drag that is over.
        guard pressedButtons() & 1 != 0 else { return endSession() }
        if session?.keyHold.look(isDown: heldKeys().contains(flag), at: time) == true {
            summonTray(at: pointer())
        }
    }

    private func summonTray(at point: CGPoint) {
        guard session?.hasSummonedTray == false else { return }
        session?.hasSummonedTray = true
        // Nothing is left to look for in this drag.
        keyWatch?.invalidate()
        keyWatch = nil
        onSummonTray(point)
    }

    /// Only while a file drag goes on and a key is chosen.
    private func watchKey() {
        keyWatch?.invalidate()
        keyWatch = nil
        guard options.trayKey != .none else { return }
        let watch = Timer(timeInterval: Self.keyLookInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.lookAtKey(at: self.now())
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        keyWatch = watch
    }

    /// A drag that ends over another app's drop target may not deliver its mouse up to monitors.
    /// While a session is open, a slow check of the button makes sure it still ends.
    private func watchButton() {
        liveness?.invalidate()
        liveness = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.pressedButtons() & 1 == 0 { self.endSession() }
            }
        }
    }

    private func endSession() {
        liveness?.invalidate()
        liveness = nil
        keyWatch?.invalidate()
        keyWatch = nil
        guard session != nil else { return }
        session = nil
        onSessionEnded()
    }
}

extension TrayKey {
    /// The modifier this key is, or nil for none.
    var flag: NSEvent.ModifierFlags? {
        switch self {
        case .none: nil
        case .option: .option
        case .control: .control
        case .shift: .shift
        case .command: .command
        }
    }
}
