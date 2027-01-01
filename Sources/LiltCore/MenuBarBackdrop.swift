import CoreGraphics
import Foundation

/// Visual style of the optional backdrop strip drawn behind the macOS menu bar.
public enum MenuBarBackdropStyle: String, CaseIterable, Sendable {
    case off
    /// Pure black strip that blends the hardware MacBook notch invisibly into the menu bar.
    case black
    /// Deep obsidian strip subtly washed with the island accent color.
    case tinted

    public var isEnabled: Bool { self != .off }
}

/// Geometry of one menu bar backdrop window on a single display, in AppKit global coordinates
/// (origin at bottom-left of the primary display).
public struct MenuBarBackdropLayout: Equatable, Sendable {
    /// Continuous-curve corner radius drawn below the menu bar on the left and right edges.
    public static let defaultCornerRadius = 12.0
    /// Minimum menu bar height used when a display reports zero inset.
    public static let minimumBarHeight = 24.0

    public var screenID: UInt32
    /// Full backdrop window frame, covering the menu bar strip plus any rounded corner ears below it.
    public var frame: CGRect
    /// Height of the solid menu bar strip at the top of `frame`.
    public var barHeight: Double
    /// Radius of the bottom-left and bottom-right corner ears below the strip; 0 when square.
    public var cornerRadius: Double

    public init(screenID: UInt32, frame: CGRect, barHeight: Double, cornerRadius: Double) {
        self.screenID = screenID
        self.frame = frame
        self.barHeight = barHeight
        self.cornerRadius = cornerRadius
    }

    /// Computes the backdrop geometry for `display`, clamped so corners never exceed half the width
    /// or the remaining viewport below the menu bar.
    public static func forDisplay(_ display: DisplayFacts, roundedCorners: Bool) -> MenuBarBackdropLayout? {
        guard display.frame.width > 0, display.frame.height > 0 else { return nil }
        let reportedMenuBar = Double(display.frame.maxY - display.visibleFrame.maxY)
        let rawBar = display.safeAreaTop > 0 ? display.safeAreaTop : max(Self.minimumBarHeight, reportedMenuBar)
        let barHeight = min(Double(display.frame.height), max(Self.minimumBarHeight, rawBar))
        let remaining = max(0, Double(display.frame.height) - barHeight)
        let radius = roundedCorners ? min(Self.defaultCornerRadius, Double(display.frame.width) / 2, remaining) : 0
        let totalHeight = barHeight + radius
        let frame = CGRect(
            x: display.frame.minX,
            y: display.frame.maxY - totalHeight,
            width: display.frame.width,
            height: totalHeight
        )
        return MenuBarBackdropLayout(screenID: display.id, frame: frame, barHeight: barHeight, cornerRadius: radius)
    }
}

/// Pure display-selection and visibility rules for the menu bar notch-hiding backdrop.
public enum MenuBarBackdropPlan {
    /// Returns the displays that should carry a backdrop window now.
    ///
    /// Returns empty when disabled or asleep, and omits any display currently showing a fullscreen app.
    /// When one or more displays have a hardware notch, those notched displays receive the backdrop.
    /// When no display has a hardware notch, the main display (where Lilt places its island) receives it
    /// so opting in still works on desktop Macs and clamshell setups.
    public static func layouts(
        for displays: [DisplayFacts],
        style: MenuBarBackdropStyle,
        roundedCorners: Bool,
        fullscreenDisplayIDs: Set<UInt32> = [],
        isAsleep: Bool = false
    ) -> [MenuBarBackdropLayout] {
        guard style.isEnabled, !isAsleep, !displays.isEmpty else { return [] }
        let notched = displays.filter { $0.hasPhysicalNotch }
        let targets = notched.isEmpty ? [displays[0]] : notched
        return targets
            .filter { !fullscreenDisplayIDs.contains($0.id) }
            .compactMap { MenuBarBackdropLayout.forDisplay($0, roundedCorners: roundedCorners) }
    }

    /// Blends pure obsidian black with a subtle wash of `accent` for `.tinted` mode, keeping the
    /// backdrop dark enough to conceal the hardware notch cleanly.
    public static func fillColor(style: MenuBarBackdropStyle, accent: ActivityColor?) -> ActivityColor {
        guard style == .tinted, let accent else {
            return ActivityColor(red: 0, green: 0, blue: 0)
        }
        let mix = 0.14
        return ActivityColor(
            red: accent.red * mix,
            green: accent.green * mix,
            blue: accent.blue * mix
        )
    }
}

extension DisplayFacts {
    /// Whether this display reports a physical camera notch splitting the top edge.
    public var hasPhysicalNotch: Bool {
        guard safeAreaTop > 0, let left = topLeftArea, let right = topRightArea else { return false }
        return right.minX > left.maxX
    }
}
