import Foundation

/// The hardware notch (or a simulated one on displays without it), in points.
public struct NotchMetrics: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var hasNotch: Bool

    public init(width: Double, height: Double, hasNotch: Bool) {
        self.width = width
        self.height = height
        self.hasNotch = hasNotch
    }

    /// Used when a display reports no notch: a sliver at the top edge that still catches the pointer.
    public static func simulated(menuBarHeight: Double) -> NotchMetrics {
        NotchMetrics(width: 170, height: max(24, menuBarHeight), hasNotch: false)
    }
}

/// The target shape of the island. The panel animates toward it with springs.
public struct IslandGeometry: Equatable, Sendable {
    public var width: Double
    public var height: Double
    /// Concave flare where the island meets the top edge of the screen.
    public var topRadius: Double
    public var bottomRadius: Double
    /// 0 for none, 1 for the full expanded shadow.
    public var shadow: Double
    public var opacity: Double

    public init(width: Double, height: Double, topRadius: Double, bottomRadius: Double, shadow: Double = 0, opacity: Double = 1) {
        self.width = width
        self.height = height
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        self.shadow = shadow
        self.opacity = opacity
    }
}

public struct IslandLayout: Equatable, Sendable {
    public var notch: NotchMetrics

    public init(notch: NotchMetrics) {
        self.notch = notch
    }

    /// Wing width beside the notch for each compact template. Wings are symmetric so the
    /// island stays centred on the notch; templates use fixed sizes so updates never resize it.
    public static func wing(for template: ActivityContent.Template) -> Double {
        switch template {
        case .nowPlaying: 44
        case .shelf: 50
        case .timer: 62
        case .battery: 54
        case .generic: 58
        }
    }

    public static let hudWing: Double = 104
    public static let peekWing: Double = 112
    public static let breathingGrow = (width: 12.0, height: 3.0)

    /// Size of the panel that hosts the island: the largest shape plus room for shadow and overshoot.
    public var canvasSize: (width: Double, height: Double) {
        let widest = max(Self.expandedSize(for: .nowPlaying, notch: notch).width, notch.width + 2 * Self.peekWing)
        let tallest = Self.expandedSize(for: .nowPlaying, notch: notch).height
        return (widest * 1.1 + 64, tallest * 1.1 + 56)
    }

    /// The open island's size for a page. The shell and the content laid out inside it both use this.
    public static func expandedSize(for page: ExpandedPage, activity: Activity?, notch: NotchMetrics) -> (width: Double, height: Double) {
        expandedSize(for: page == .dropZone ? .shelf : activity?.content.template, notch: notch)
    }

    public static func expandedSize(for template: ActivityContent.Template?, notch: NotchMetrics) -> (width: Double, height: Double) {
        switch template {
        case .nowPlaying: (430, notch.height + 150)
        case .shelf: (430, notch.height + 122)
        case .timer: (390, notch.height + 104)
        case .battery: (370, notch.height + 92)
        case .generic: (390, notch.height + 100)
        case nil: (390, notch.height + 112)
        }
    }

    public func geometry(for presentation: Presentation, breathing: Bool = false) -> IslandGeometry {
        let h = notch.height
        var geometry: IslandGeometry
        switch presentation {
        case .hidden:
            geometry = dormant
            geometry.opacity = 0
            return geometry
        case .dormant:
            geometry = dormant
        case .compact(let primary, _):
            let wing = Self.wing(for: primary.content.template)
            geometry = IslandGeometry(width: notch.width + 2 * wing, height: h, topRadius: 6, bottomRadius: compactRadius)
        case .hud:
            geometry = IslandGeometry(width: notch.width + 2 * Self.hudWing, height: h, topRadius: 6, bottomRadius: compactRadius)
        case .peek:
            geometry = IslandGeometry(width: notch.width + 2 * Self.peekWing, height: h + 48, topRadius: 8, bottomRadius: 24, shadow: 0.6)
        case .expanded(let page, let activity):
            let size = Self.expandedSize(for: page, activity: activity, notch: notch)
            return IslandGeometry(width: size.width, height: size.height, topRadius: 10, bottomRadius: 32, shadow: 1)
        }
        if breathing {
            geometry.width += Self.breathingGrow.width
            geometry.height += Self.breathingGrow.height
            geometry.bottomRadius += 2
        }
        return geometry
    }

    private var compactRadius: Double { (notch.height * 0.42).rounded() }

    /// At rest the island sits exactly under the hardware notch, which hides it; on displays
    /// without a notch it is a thin sliver that still catches the pointer.
    private var dormant: IslandGeometry {
        if notch.hasNotch {
            return IslandGeometry(width: notch.width, height: notch.height, topRadius: 0, bottomRadius: 8)
        }
        return IslandGeometry(width: 116, height: 6, topRadius: 0, bottomRadius: 3)
    }
}
