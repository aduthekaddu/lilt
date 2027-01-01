import AppKit
import LiltCore

extension NSPanel {
    func hideFromCapture(_ hidden: Bool) {
        let sharing: NSWindow.SharingType = hidden ? .none : .readOnly
        if sharingType != sharing { sharingType = sharing }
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
                after: (TimeInterval, DispatchWorkItem) -> Void, publish: () -> Void = {}) {
        let before = isHidden
        let ticket = curtain.update(mode, isPrivate: isPrivate())
        if wait != nil && !curtain.isRising {
            wait?.cancel()
            wait = nil
        }
        if isHidden != before { apply(isHidden) }
        publish()
        guard let ticket else { return }

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.whenStill { [weak self] in
                    guard let self else { return }
                    self.curtain.settled(ticket)
                    guard !self.isHidden else { return }
                    self.wait = nil
                    self.apply(false)
                }
            }
        }
        wait = work
        // A bubble fades on the silhouette's spring. Wait until even its last pixel is clear.
        let settle = motion.spring(.open).settlingTime(tolerance: 0.001)
        after(max(settle, motion.contentFade.exit, motion.pageSwap.exit), work)
    }
}
