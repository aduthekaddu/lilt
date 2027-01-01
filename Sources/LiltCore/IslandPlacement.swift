import CoreGraphics

/// What macOS reports about one display. Rectangles are in global coordinates (origin bottom-left).
public struct DisplayFacts: Equatable, Sendable {
    public var id: UInt32
    public var frame: CGRect
    /// The part the menu bar and the Dock leave free.
    public var visibleFrame: CGRect
    /// The height of the strip beside the camera housing; 0 without one.
    public var safeAreaTop: Double
    /// The usable areas left and right of the housing, nil without one. Some displays report them
    /// in their own coordinates rather than global ones.
    public var topLeftArea: CGRect?
    public var topRightArea: CGRect?

    public init(id: UInt32, frame: CGRect, visibleFrame: CGRect, safeAreaTop: Double = 0,
                topLeftArea: CGRect? = nil, topRightArea: CGRect? = nil) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.topLeftArea = topLeftArea
        self.topRightArea = topRightArea
    }
}

/// Where the island goes: the display with a notch if there is one, otherwise the main
/// display with a simulated notch.
public struct IslandPlacement: Equatable, Sendable {
    public var screenID: UInt32
    public var screenFrame: CGRect
    public var notch: NotchMetrics
    public var notchCenterX: CGFloat

    /// `displays` in the order macOS lists them: the main display, the one with the menu bar, is
    /// first. The display with the active window changes with every click, so it does not count.
    public static func on(_ displays: [DisplayFacts]) -> IslandPlacement? {
        if let notched = displays.lazy.compactMap(underNotch).first { return notched }
        guard let main = displays.first else { return nil }
        let menuBar = main.frame.maxY - main.visibleFrame.maxY
        return IslandPlacement(screenID: main.id, screenFrame: main.frame, notch: .simulated(menuBarHeight: Double(menuBar)),
                               notchCenterX: main.frame.midX)
    }

    /// Nil unless there is a strip beside the housing and a gap between its two areas.
    private static func underNotch(of display: DisplayFacts) -> IslandPlacement? {
        guard display.safeAreaTop > 0, let left = display.topLeftArea, let right = display.topRightArea,
              right.minX > left.maxX else { return nil }
        let frame = display.frame
        let width = right.minX - left.maxX
        // The auxiliary areas are reported in the screen's own space on some displays.
        let offset = left.minX < frame.minX - 1 || (left.minX == 0 && frame.minX != 0) ? frame.minX : 0
        return IslandPlacement(screenID: display.id, screenFrame: frame,
                               notch: NotchMetrics(width: Double(width), height: display.safeAreaTop, hasNotch: true),
                               notchCenterX: left.maxX + offset + width / 2)
    }
}
