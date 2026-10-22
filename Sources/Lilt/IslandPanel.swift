import AppKit

/// The borderless window that hosts one island. It never resizes. It takes key focus only while a
/// menu is tracking, and it does not activate the app.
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

    /// Menu tracking does not deliver a click to an item unless the window can be key.
    /// The panel is non-activating, so this does not bring Lilt forward.
    private var keyForMenu = false
    override var canBecomeKey: Bool { keyForMenu }
    override var canBecomeMain: Bool { false }

    func trackMenu(_ body: () -> Void) {
        let onlyIfNeeded = becomesKeyOnlyIfNeeded
        becomesKeyOnlyIfNeeded = false
        keyForMenu = true
        makeKey()
        body()
        keyForMenu = false
        if isKeyWindow { resignKey() }
        becomesKeyOnlyIfNeeded = onlyIfNeeded
    }
}
