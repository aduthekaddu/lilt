import AppKit

/// The borderless window that hosts one island. It never resizes and never takes focus.
///
/// Mouse handling is left to the window server's per-pixel hit testing: clear pixels pass
/// clicks to whatever is underneath (menu bar items included), and the island's own opaque
/// pixels receive them. `ignoresMouseEvents` is deliberately never set, because setting it
/// to either value turns that per-pixel behaviour off.
final class IslandPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above the menu bar and status items, below menus and pop-ups.
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        isExcludedFromWindowsMenu = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
