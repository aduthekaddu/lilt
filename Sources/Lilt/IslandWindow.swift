import AppKit
import LiltCore
import SwiftUI

extension IslandPlacement {
    @MainActor
    static func current() -> IslandPlacement? {
        on(NSScreen.screens.map(DisplayFacts.init))
    }
}

extension DisplayFacts {
    @MainActor
    init(_ screen: NSScreen) {
        self.init(id: (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0,
                  frame: screen.frame, visibleFrame: screen.visibleFrame, safeAreaTop: Double(screen.safeAreaInsets.top),
                  topLeftArea: screen.auxiliaryTopLeftArea, topRightArea: screen.auxiliaryTopRightArea)
    }
}

/// The panel plus its host view, positioned so the canvas hangs from the top edge,
/// centred on the notch.
@MainActor
final class IslandWindow {
    let panel: IslandPanel
    let host: IslandHostView
    var onPaste: (() -> Bool)?
    /// macOS says that the island is covered or out of sight, or that it can be seen again.
    var onSeenChange: () -> Void = {}
    var isSeen: Bool { panel.occlusionState.contains(.visible) }
    private var occlusion: NSObjectProtocol?

    init(controller: IslandController, actions: IslandActions, artwork: ArtworkProvider, companion: CompanionModel? = nil) {
        let size = controller.canvasSize
        panel = IslandPanel(frame: NSRect(origin: .zero, size: size))
        host = IslandHostView(controller: controller, actions: actions, artwork: artwork, companion: companion)
        panel.contentView = host
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSeenChange() }
        }
        panel.keyContent = host.focusTarget
        panel.onEscape = { [weak controller] in controller?.send(.escape) }
        panel.onKey = { [weak controller, weak self] chord in
            guard let controller else { return false }
            if controller.model.isExpanded, !controller.model.isEditing, chord.isPinToggle {
                controller.send(.togglePin)
                return true
            }
            if controller.model.isExpanded, !controller.model.isEditing, chord.isOpenLine {
                if !chord.isRepeat { controller.send(.openLine) }
                return true
            }
            if controller.model.isExpanded, !controller.model.isEditing, chord.isPaste {
                return self?.onPaste?() ?? false
            }
            if controller.model.isExpanded, !controller.model.isEditing, chord.isToggleDuo, controller.model.canShowDuo {
                if !chord.isRepeat { controller.send(.toggleDuo) }
                return true
            }
            if let self, controller.handleShelfKey(chord, actions: actions, panel: self.panel) { return true }
            if !controller.model.pageActions.isEmpty, let event = chord.actionEvent {
                if !chord.isHeldPress { controller.send(event) }
                return true
            }
            if controller.model.isExpanded, let event = chord.pageStepEvent {
                controller.send(event)
                return true
            }
            return false
        }
        panel.clickClaimsKey = { [weak controller] in controller?.model.isExpanded == true }
        panel.isTyping = { [weak controller] in controller?.model.isEditing == true }
        panel.suspendPointerReports = { [weak host] in host?.holdPointerReports() ?? 0 }
        panel.resumePointerReports = { [weak host] generation in host?.releasePointerReports(generation: generation) }
        controller.onGeometryTarget = { [weak host] geometry in host?.setTarget(geometry) }
        controller.onEditingEnded = { [weak panel] in panel?.endTyping() }
        controller.onKeyboardFocus = { [weak panel, weak controller] claim in
            guard claim else {
                actions.line.settleKeys()
                panel?.yieldKey()
                return
            }
            panel?.claimKey()
            // The line can be in view already without the keys, or still on its way.
            if let controller, controller.model.isEditing, controller.model.expansion.page == .line { actions.line.takeKeys() }
        }
    }

    deinit { occlusion.map(NotificationCenter.default.removeObserver) }

    func place(_ placement: IslandPlacement, canvas: CGSize) {
        let frame = NSRect(x: (placement.notchCenterX - canvas.width / 2).rounded(),
                           y: placement.screenFrame.maxY - canvas.height,
                           width: canvas.width, height: canvas.height)
        panel.setFrame(frame, display: true)
    }

    func show() {
        panel.orderFrontRegardless()
    }
}
