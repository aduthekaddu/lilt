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
    /// Whether an app is fullscreen on the display. `windows` are those on screen, front to back, and
    /// `frontmost` is the app that has the keyboard.
    public static func isOn(_ display: CGRect, safeTop: Double, frontmost: Int32?, windows: [WindowFacts]) -> Bool {
        let here = windows.filter { display.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        let ordinary = here.filter { $0.layer == 0 }
        func covers(_ owner: Int32) -> Bool { ordinary.contains { $0.owner == owner && spans($0.frame, display, safeTop) } }
        if let frontmost, covers(frontmost) { return true }
        // The keyboard can be on another display, or with a panel over the fullscreen app, which stays
        // where it is. An ordinary window as large as the display has the menu bar over it.
        guard let top = ordinary.first, !here.contains(where: { $0.layer == menuBarLayer && $0.frame.width == display.width }) else { return false }
        return covers(top.owner)
    }

    private static let menuBarLayer = Int(CGWindowLevelForKey(.mainMenuWindow))

    /// Spans the display's width and reaches from the notch line, or the top, to the bottom edge.
    private static func spans(_ window: CGRect, _ display: CGRect, _ safeTop: Double) -> Bool {
        abs(window.minX - display.minX) < 1 && abs(window.width - display.width) < 1
            && window.minY - display.minY <= safeTop + 1 && abs(window.maxY - display.maxY) < 1
    }
}
