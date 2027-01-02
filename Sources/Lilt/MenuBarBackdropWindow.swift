import AppKit
import LiltCore
import QuartzCore
import SwiftUI

/// Draws the menu bar strip with optional continuous-curvature bottom viewport corners.
/// Shared by the live AppKit `CAShapeLayer` and the Settings > Appearance preview.
enum MenuBarBackdropPath {
    /// Continuous-curve control factor matching `IslandShape` and Apple display corners.
    private static let cornerFactor: CGFloat = 0.62

    /// Returns a closed path in top-left (flipped) coordinates covering the menu bar strip
    /// and, when `cornerRadius > 0`, the top-left and top-right rounded viewport corner ears.
    static func cgPath(width: CGFloat, barHeight: CGFloat, cornerRadius: CGFloat) -> CGPath {
        let w = max(0, width)
        let b = max(0, barHeight)
        let r = min(max(0, cornerRadius), w / 2)
        guard w > 0, b > 0 else { return CGMutablePath() }
        if r <= 0 {
            return CGPath(rect: CGRect(x: 0, y: 0, width: w, height: b), transform: nil)
        }
        let k = Self.cornerFactor
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: w, y: 0))
        path.addLine(to: CGPoint(x: w, y: b + r))
        path.addCurve(
            to: CGPoint(x: w - r, y: b),
            control1: CGPoint(x: w, y: b + r - r * k),
            control2: CGPoint(x: w - r + r * k, y: b)
        )
        path.addLine(to: CGPoint(x: r, y: b))
        path.addCurve(
            to: CGPoint(x: 0, y: b + r),
            control1: CGPoint(x: r - r * k, y: b),
            control2: CGPoint(x: 0, y: b + r - r * k)
        )
        path.closeSubpath()
        return path
    }

    static func swiftUIPath(width: CGFloat, barHeight: CGFloat, cornerRadius: CGFloat) -> Path {
        Path(cgPath(width: width, barHeight: barHeight, cornerRadius: cornerRadius))
    }
}

/// Static layer-backed view drawn once per geometry or color change; zero timers and zero wakeups.
final class MenuBarBackdropView: NSView {
    private let shapeLayer = CAShapeLayer()
    private(set) var currentLayout: MenuBarBackdropLayout?
    private(set) var currentColor: ActivityColor?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.isGeometryFlipped = true
        shapeLayer.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        root.addSublayer(shapeLayer)
        layer = root
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(layout: MenuBarBackdropLayout, color: ActivityColor) {
        if currentLayout != layout {
            currentLayout = layout
            let bounds = CGRect(origin: .zero, size: layout.frame.size)
            shapeLayer.frame = bounds
            shapeLayer.path = MenuBarBackdropPath.cgPath(
                width: bounds.width,
                barHeight: CGFloat(layout.barHeight),
                cornerRadius: CGFloat(layout.cornerRadius)
            )
        }
        if currentColor != color {
            currentColor = color
            shapeLayer.fillColor = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1).cgColor
        }
    }

    /// Exposed for geometry verification in tests.
    var renderedPath: CGPath? { shapeLayer.path }
}

/// Click-through panel positioned strictly below macOS menu bar items and below `IslandPanel`.
final class MenuBarBackdropPanel: NSPanel {
    /// One level below `kCGMainMenuWindowLevel`, leaving every menu bar title, status icon,
    /// and `IslandPanel` above it while rounding the top corners of normal windows below.
    static let backdropLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)

    let backdropView = MenuBarBackdropView(frame: .zero)

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = Self.backdropLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        contentView = backdropView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// AppKit otherwise pushes borderless panels down below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Manages one click-through backdrop panel per targeted display. Adapts to preference, display,
/// fullscreen, and sleep changes with zero background work at rest.
@MainActor
final class MenuBarBackdropController {
    private let displays: () -> [DisplayFacts]
    private let makePanel: (NSRect) -> MenuBarBackdropPanel
    private let orderFront: (MenuBarBackdropPanel) -> Void
    private(set) var panels: [UInt32: MenuBarBackdropPanel] = [:]

    var style: MenuBarBackdropStyle = .off
    var roundedCorners = true
    var accent: ActivityColor?
    var reduceMotion = false
    private(set) var isAsleep = false
    private(set) var fullscreenDisplayIDs: Set<UInt32> = []

    init(
        displays: @escaping () -> [DisplayFacts] = { NSScreen.screens.map(DisplayFacts.init) },
        makePanel: @escaping (NSRect) -> MenuBarBackdropPanel = { MenuBarBackdropPanel(frame: $0) },
        orderFront: @escaping (MenuBarBackdropPanel) -> Void = { $0.orderFrontRegardless() }
    ) {
        self.displays = displays
        self.makePanel = makePanel
        self.orderFront = orderFront
    }

    func update(style: MenuBarBackdropStyle, roundedCorners: Bool, accent: ActivityColor?, reduceMotion: Bool) {
        self.style = style
        self.roundedCorners = roundedCorners
        self.accent = accent
        self.reduceMotion = reduceMotion
        sync()
    }

    func setFullscreen(_ isFullscreen: Bool, on displayID: UInt32?) {
        let next: Set<UInt32>
        if isFullscreen, let displayID {
            next = [displayID]
        } else {
            next = []
        }
        guard next != fullscreenDisplayIDs else { return }
        fullscreenDisplayIDs = next
        sync()
    }

    func setAsleep(_ asleep: Bool) {
        guard asleep != isAsleep else { return }
        isAsleep = asleep
        sync()
    }

    func sync() {
        let layouts = MenuBarBackdropPlan.layouts(
            for: displays(),
            style: style,
            roundedCorners: roundedCorners,
            fullscreenDisplayIDs: fullscreenDisplayIDs,
            isAsleep: isAsleep
        )
        let activeIDs = Set(layouts.map(\.screenID))
        for (id, panel) in panels where !activeIDs.contains(id) {
            panel.orderOut(nil)
            panel.close()
            panels.removeValue(forKey: id)
        }
        let color = MenuBarBackdropPlan.fillColor(style: style, accent: accent)
        for layout in layouts {
            if let existing = panels[layout.screenID] {
                if existing.frame != layout.frame {
                    existing.setFrame(layout.frame, display: true)
                }
                existing.backdropView.apply(layout: layout, color: color)
            } else {
                let panel = makePanel(layout.frame)
                panel.backdropView.apply(layout: layout, color: color)
                panels[layout.screenID] = panel
                if reduceMotion {
                    panel.alphaValue = 1
                    orderFront(panel)
                } else {
                    panel.alphaValue = 0
                    orderFront(panel)
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.16
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().alphaValue = 1
                    }
                }
            }
        }
    }

    func hideAll() {
        for panel in panels.values {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
    }
}
