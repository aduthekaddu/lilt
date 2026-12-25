import AppKit
import SwiftUI
@testable import Lilt

/// One of Lilt's views in the island's panel, with a pointer that exists only in this process.
/// SwiftUI takes clicks only in a window that is on screen, so the panel is ordered in, but far
/// off every display, fully transparent and never key. Points are the view's own, from its top left.
@MainActor
final class OffscreenPointer<Content: View> {
    let hosting: FirstMouseHostingView<Content>
    let panel: IslandPanel
    private let size: CGSize
    private var isInside = false

    init(_ view: Content, size: CGSize) {
        _ = NSApplication.shared
        self.size = size
        hosting = FirstMouseHostingView(rootView: view)
        panel = IslandPanel(frame: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size))
        panel.contentView = hosting
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// Lets SwiftUI take in what just happened.
    func settle(_ seconds: TimeInterval = 0.01) async {
        try? await Task.sleep(for: .seconds(seconds))
        hosting.layoutSubtreeIfNeeded()
    }

    func move(to point: CGPoint) async {
        if !isInside, let area = hosting.trackingAreas.first(where: { $0.owner === hosting && $0.options.contains(.mouseMoved) }),
           let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: location(point), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                context: nil, eventNumber: 0, trackingNumber: unsafeBitCast(area, to: Int.self), userData: nil) {
            isInside = true
            hosting.mouseEntered(with: entered)
        }
        if let moved = event(.mouseMoved, at: point) { hosting.mouseMoved(with: moved) }
        await settle()
    }

    func click(_ point: CGPoint) async {
        if let down = event(.leftMouseDown, at: point) { panel.sendEvent(down) }
        await settle()
        if let up = event(.leftMouseUp, at: point) { panel.sendEvent(up) }
        await settle()
    }

    /// The menu a right-click at `point` opens, without putting it on screen.
    func contextMenu(at point: CGPoint) -> NSMenu? {
        event(.rightMouseDown, at: point).flatMap(hosting.menu(for:))
    }

    func press(_ characters: String, code: UInt16) {
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                          characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        else { return }
        panel.sendEvent(down)
    }

    /// What is drawn now.
    var picture: Data? {
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    private func location(_ point: CGPoint) -> NSPoint { NSPoint(x: point.x, y: size.height - point.y) }

    private func event(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: location(point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
}
