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

        var isEnabled: Bool { shake || approach }
    }

    var options = Options() {
        didSet { if options != oldValue { restart() } }
    }

    /// The island's open drop zone in screen coordinates, or nil when there is no island.
    var dropZone: () -> CGRect? = { nil }
    var onShake: (CGPoint) -> Void = { _ in }
    /// True when a file drag comes near the drop zone, false when it has moved away.
    var onApproach: (Bool) -> Void = { _ in }
    var onSessionEnded: () -> Void = {}

    private struct Session {
        var shake: ShakeDetector
        var approach = DragApproach()
    }

    private var monitors: [Any] = []
    /// The drag pasteboard's change count at mouse down, until this press is known to be a file drag or not.
    private var pressChangeCount: Int?
    private var lastPasteboardCheck: TimeInterval = 0
    private var session: Session?
    private var liveness: Timer?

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
        session = Session(shake: ShakeDetector(sensitivity: options.sensitivity))
        watchButton()
        return true
    }

    private func sample(at time: TimeInterval) {
        guard session != nil else { return }
        let point = NSEvent.mouseLocation
        if options.shake, session?.shake.add(DragSample(time: time, x: point.x, y: point.y)) == true {
            onShake(point)
        }
        if options.approach, let zone = dropZone(), let change = session?.approach.update(pointer: point, zone: zone) {
            onApproach(change == .approached)
        }
    }

    /// A drag that ends over another app's drop target may not deliver its mouse up to monitors.
    /// While a session is open, a slow check of the button makes sure it still ends.
    private func watchButton() {
        liveness?.invalidate()
        liveness = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSEvent.pressedMouseButtons & 1 == 0 { self?.endSession() }
            }
        }
    }

    private func endSession() {
        liveness?.invalidate()
        liveness = nil
        guard session != nil else { return }
        session = nil
        onSessionEnded()
    }
}
