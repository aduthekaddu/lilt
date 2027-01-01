import AppKit
import LiltCore
import Quartz

extension NSWindow {
    /// Sets it each time and never asks first: while a window is filmed, `sharingType` can go on answering `.none`
    /// after the window is back in the picture, and then a check for a change leaves it there.
    func hideFromCapture(_ hidden: Bool) { sharingType = hidden ? .none : .readOnly }
}

/// A panel of Lilt's own, which comes back into pictures by its own rule.
protocol CapturedByRule: NSPanel {}

/// Tooltips, menus and Quick Look are windows of AppKit's, and name files, meetings and questions. So while
/// anything is hidden, every window without a rule of its own is, but those with a title bar, such as Settings,
/// and what AppKit keeps for the symbol in the menu bar.
@MainActor
final class PassingWindows {
    var mode = CaptureHiding.nothing {
        didSet {
            guard mode != oldValue else { return }
            watch.map(NotificationCenter.default.removeObserver)
            // AppKit posts this also just before a window comes on screen, which is in time for its first frame.
            watch = mode == .nothing ? nil : NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { note in
                MainActor.assumeIsolated { (note.object as? NSWindow).map { Self.hide($0, true) } }
            }
            for window in NSApp.windows { Self.hide(window, mode != .nothing) }
        }
    }
    private var watch: NSObjectProtocol?

    private static func hide(_ window: NSWindow, _ hidden: Bool) {
        guard !(window is CapturedByRule), window.level != .statusBar,
              window is QLPreviewPanel || !window.styleMask.contains(.titled) else { return }
        window.hideFromCapture(hidden)
    }
}

/// One per island or piece. A piece and its neck always change together.
@MainActor
final class PanelCapture {
    private var curtain = CaptureCurtain()
    private var wait: DispatchWorkItem?
    var whenStill: (@escaping () -> Void) -> Void = { $0() }
    var isHidden: Bool { curtain.isHidden }
    var apply: (Bool) -> Void = { _ in } {
        didSet { apply(isHidden) }
    }

    func update(_ mode: CaptureHiding, isPrivate: @autoclosure () -> Bool, motion: MotionSystem,
                after: @escaping (TimeInterval, DispatchWorkItem) -> Void, publish: () -> Void = {}) {
        let before = isHidden
        let ticket = curtain.update(mode, isPrivate: isPrivate())
        if wait != nil && !curtain.isRising {
            wait?.cancel()
            wait = nil
        }
        if isHidden != before { apply(isHidden) }
        publish()
        guard let ticket else { return }

        // A bubble fades on the silhouette's spring. Wait until even its last pixel is clear.
        let settle = motion.spring(.open).settlingTime(tolerance: 0.001)
        let fade = max(motion.contentFade.exit, motion.pageSwap.exit)
        schedule(after: max(settle, fade), after) { [weak self] in
            // On a busy Mac the fade may begin only now, with the first frame that is drawn again.
            self?.schedule(after: fade + 0.05, after) {
                self?.whenStill {
                    guard let self else { return }
                    self.curtain.settled(ticket)
                    guard !self.isHidden else { return }
                    self.wait = nil
                    self.apply(false)
                }
            }
        }
    }

    private func schedule(after delay: TimeInterval, _ after: (TimeInterval, DispatchWorkItem) -> Void, _ then: @escaping @MainActor () -> Void) {
        let work = DispatchWorkItem { MainActor.assumeIsolated(then) }
        wait = work
        after(delay, work)
    }
}
