import AppKit
import LiltCore
import SwiftUI

/// Where the island goes: the display with a notch if there is one, otherwise the main
/// display with a simulated notch.
struct IslandPlacement: Equatable {
    var screenID: CGDirectDisplayID
    var screenFrame: NSRect
    var notch: NotchMetrics
    var notchCenterX: CGFloat

    @MainActor
    static func current() -> IslandPlacement? {
        let screens = NSScreen.screens
        let notched = screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil }
        guard let screen = notched ?? NSScreen.main ?? screens.first else { return nil }
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let frame = screen.frame
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = right.minX - left.maxX
            // The auxiliary areas are reported in the screen's own space on some displays.
            let offset = left.minX < frame.minX - 1 || (left.minX == 0 && frame.minX != 0) ? frame.minX : 0
            return IslandPlacement(screenID: id, screenFrame: frame,
                                   notch: NotchMetrics(width: Double(width), height: Double(screen.safeAreaInsets.top), hasNotch: true),
                                   notchCenterX: left.maxX + offset + width / 2)
        }
        let menuBar = frame.maxY - screen.visibleFrame.maxY
        return IslandPlacement(screenID: id, screenFrame: frame, notch: .simulated(menuBarHeight: Double(menuBar)),
                               notchCenterX: frame.midX)
    }
}

/// The panel plus its host view, positioned so the canvas hangs from the top edge,
/// centred on the notch.
@MainActor
final class IslandWindow {
    let panel: IslandPanel
    let host: IslandHostView

    init(controller: IslandController, actions: IslandActions, artwork: ArtworkProvider) {
        let size = controller.canvasSize
        panel = IslandPanel(frame: NSRect(origin: .zero, size: size))
        host = IslandHostView(controller: controller, actions: actions, artwork: artwork)
        panel.contentView = host
        panel.keyContent = host.focusTarget
        panel.onEscape = { [weak controller] in controller?.send(.escape) }
        panel.clickClaimsKey = { [weak controller] in controller?.model.isExpanded == true }
        panel.isTyping = { [weak controller] in controller?.model.isEditing == true }
        panel.suspendPointerReports = { [weak host] in host?.holdPointerReports() ?? 0 }
        panel.resumePointerReports = { [weak host] generation in host?.releasePointerReports(generation: generation) }
        controller.onGeometryTarget = { [weak host] geometry in host?.setTarget(geometry) }
        controller.onKeyboardFocus = { [weak panel] claim in
            if claim { panel?.claimKey() } else { panel?.yieldKey() }
        }
    }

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
