import CoreGraphics

/// What macOS reports about one window on screen. The frame is in global coordinates with the origin
/// at the top left of the main display.
public struct WindowFacts: Equatable, Sendable {
    public var owner: Int32
    /// 0 for an app's ordinary windows.
    public var layer: Int
    public var frame: CGRect

    public init(owner: Int32, layer: Int, frame: CGRect) {
        self.owner = owner
        self.layer = layer
        self.frame = frame
    }
}

public enum Fullscreen {
    /// Whether an app is fullscreen on the display. `windows` are those on screen, `everyWindow` those of
    /// all Spaces, and `frontmost` is the app that has the keyboard.
    ///
    /// With the Dock hidden, a maximised window has the same frame as one in native fullscreen, and macOS
    /// lists the menu bar for both. Only the Space differs: a fullscreen one shows no desktop.
    public static func isOn(_ display: CGRect, safeTop: Double, frontmost: Int32?, windows: [WindowFacts],
                            everyWindow: @autoclosure () -> [WindowFacts]) -> Bool {
        let here = windows.filter { display.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        let large = here.filter { $0.layer == 0 && spans($0.frame, display, safeTop) }
        let menuBar = here.first { $0.layer == menuBarLayer && $0.frame.width == display.width }
        let belowMenuBar = menuBar?.frame.maxY ?? display.minY + safeTop + 1
        // Such as a game that covers the display without a Space of its own.
        if large.contains(where: { $0.owner == frontmost && $0.frame.minY <= belowMenuBar - 1 }) { return true }
        guard !large.isEmpty, !here.contains(where: isDesktop) else { return false }
        // The keyboard can be on another display, or with a panel over the fullscreen app. Finder can also
        // have no desktop at all, and then a missing one says nothing about a window behind.
        return large.contains { $0.owner == frontmost } || everyWindow().contains(where: isDesktop)
    }

    private static let menuBarLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
    private static let desktopLayer = Int(CGWindowLevelForKey(.desktopIconWindow))

    private static func isDesktop(_ window: WindowFacts) -> Bool { window.layer == desktopLayer }

    /// Spans the display's width and reaches from the notch line, or the top, to the bottom edge.
    private static func spans(_ window: CGRect, _ display: CGRect, _ safeTop: Double) -> Bool {
        abs(window.minX - display.minX) < 1 && abs(window.width - display.width) < 1
            && window.minY - display.minY <= safeTop + 1 && abs(window.maxY - display.maxY) < 1
    }
}
