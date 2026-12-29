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

/// A second activity's bubble: a circle that hangs beside the right wing, clear of it.
public struct BubbleGeometry: Equatable, Sendable {
    /// The bubble's centre, in points from the island's horizontal centre (x) and top edge (y).
    public var x: Double
    public var y: Double
    public var diameter: Double

    /// Clear space between the wing and the bubble. Clicks there go to whatever is underneath.
    public static let gap = 8.0

    /// A little smaller than the menu bar, so it is a circle of its own and not cut by the screen's edge.
    public static func diameter(notch: NotchMetrics) -> Double { notch.height - 4 }

    /// Beside an island of this width.
    init(besideWidth width: Double, notch: NotchMetrics) {
        let diameter = Self.diameter(notch: notch)
        self.init(x: width / 2 + Self.gap + diameter / 2, y: notch.height / 2, diameter: diameter)
    }

    init(x: Double, y: Double, diameter: Double) {
        self.x = x
        self.y = y
        self.diameter = diameter
    }

    /// Where the bubble is while no activity needs it: out of sight behind the right wing. It comes
    /// out from there and goes back, so it leaves and joins the island in one movement.
    public static func tucked(behind island: IslandGeometry, notch: NotchMetrics) -> BubbleGeometry {
        let diameter = min(Self.diameter(notch: notch), island.height)
        return BubbleGeometry(x: min(notch.width, island.width - 2 * diameter) / 2 + diameter / 2,
                              y: min(notch.height, island.height) / 2, diameter: diameter)
    }
}

/// A patch of the open island around a pointer that lies where a page brought in by a swipe does not
/// reach. It keeps the pointer on the island, so the next swipe does not go to the app underneath.
public struct Foothold: Equatable, Sendable {
    public static let side = 24.0
    /// How far fingers that land on a trackpad can move the pointer. A page that ends closer to it does not
    /// reach it: the next swipe could begin off the page.
    static let drift = 3.0

    /// Its centre, where the pointer lay, in points from the island's horizontal centre (x) and top edge (y).
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Without its right and bottom edges, as macOS counts a pointer in a tracking area.
    public func contains(x: Double, y: Double) -> Bool {
        let half = Self.side / 2
        return (-half..<half).contains(x - self.x) && (-half..<half).contains(y - self.y)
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
    /// The second activity's bubble, or nil when the island shows at most one.
    public var bubble: BubbleGeometry?
    /// The pointer's foothold beside the open page (`IslandLayout.restingGeometry`).
    public var foothold: Foothold?

    public init(width: Double, height: Double, topRadius: Double, bottomRadius: Double, shadow: Double = 0, opacity: Double = 1,
                bubble: BubbleGeometry? = nil) {
        self.width = width
        self.height = height
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        self.shadow = shadow
        self.opacity = opacity
        self.bubble = bubble
    }

    /// Whether a point is inside the open island's outline, in points from its horizontal centre and top
    /// edge. Its corners are drawn a little fuller than the circles meant here (`IslandShape`).
    public func reaches(x: Double, y: Double) -> Bool {
        let toSide = width / 2 - abs(x), toBottom = height - y
        guard toSide > 0, toBottom > 0 else { return false }
        return toSide >= bottomRadius || toBottom >= bottomRadius
            || hypot(bottomRadius - toSide, bottomRadius - toBottom) < bottomRadius
    }

    /// Whether the open island reaches a pointer that lies here, also once it has moved by `drift`. The
    /// outline is widest at the top, so the lower corners tell.
    public func reaches(_ pointer: Foothold) -> Bool {
        let drift = Foothold.drift
        return reaches(x: pointer.x - drift, y: pointer.y + drift) && reaches(x: pointer.x + drift, y: pointer.y + drift)
    }
}

public struct IslandLayout: Equatable, Sendable {
    public var notch: NotchMetrics
    public var openSize: OpenSize

    public init(notch: NotchMetrics, openSize: OpenSize = .standard) {
        self.notch = notch
        self.openSize = openSize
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
    /// It is measured at the largest open size whatever the setting, so changing it never resizes the panel.
    public var canvasSize: (width: Double, height: Double) {
        // Only generic pages carry actions, and the action row makes them taller.
        let largest = Self.templates.map { Self.expandedSize(for: $0, notch: notch, openSize: .large) }
            + [Self.expandedSize(for: .generic, notch: notch, openSize: .large, extraHeight: Self.actionRowHeight)]
        let widest = max(largest.map(\.width).max() ?? 0, notch.width + 2 * Self.peekWing)
        let tallest = largest.map(\.height).max() ?? 0
        return (widest * 1.1 + 64, tallest * 1.1 + 56)
    }

    /// Every kind of open page: home (`nil`) and one per template.
    public static let templates: [ActivityContent.Template?] = [nil] + ActivityContent.Template.allCases.map { $0 }

    /// The open island's size for a page. The shell and the content laid out inside it both use this.
    public static func expandedSize(for page: ExpandedPage, activity: Activity?, notch: NotchMetrics,
                                    openSize: OpenSize = .standard) -> (width: Double, height: Double) {
        let template = page == .dropZone ? .shelf : activity?.content.template
        let actionRow = page != .dropZone && activity?.actions.isEmpty == false ? actionRowHeight : 0
        return expandedSize(for: template, notch: notch, openSize: openSize, extraHeight: actionRow)
    }

    public static func expandedSize(for template: ActivityContent.Template?, notch: NotchMetrics,
                                    openSize: OpenSize = .standard) -> (width: Double, height: Double) {
        expandedSize(for: template, notch: notch, openSize: openSize, extraHeight: 0)
    }

    /// `extraHeight` is room the standard page adds for its content (an activity's action row). It
    /// scales with the rest of the page, as the gaps around that content do (`OpenSpacing` in the app).
    private static func expandedSize(for template: ActivityContent.Template?, notch: NotchMetrics, openSize: OpenSize,
                                     extraHeight: Double) -> (width: Double, height: Double) {
        let base = standardExpandedSize(for: template, notch: notch)
        let size = (width: openSize.scale(base.width), height: openSize.scale(base.height + extraHeight))
        // Beside a very wide notch, keep room for one page button (the overflow menu) in each wing.
        return (max(size.width, minimumExpandedWidth(notch: notch)), size.height)
    }

    private static func standardExpandedSize(for template: ActivityContent.Template?, notch: NotchMetrics) -> (width: Double, height: Double) {
        switch template {
        case .nowPlaying: (430, notch.height + 150)
        // Tiles hold a thumbnail and up to two lines of the file's name.
        case .shelf: (430, notch.height + 134)
        case .timer: (390, notch.height + 104)
        case .battery: (370, notch.height + 92)
        case .generic: (390, notch.height + 100)
        case nil: (390, notch.height + 112)
        }
    }

    /// The narrowest open island that still fits one page button beside the notch.
    public static func minimumExpandedWidth(notch: NotchMetrics) -> Double {
        notch.width + 2 * (pageButtonEdgeInset + pageButtonNotchClearance + pageButtonWidth)
    }

    /// `hover` is the part of the closed island under the pointer, which grows a little. The
    /// island pushes its bubble along as it grows; the bubble grows where it is, so it never moves
    /// away from the pointer that is on it.
    public func geometry(for presentation: Presentation, hover: Pointer = .outside) -> IslandGeometry {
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
        case .peek(let activity, _):
            let answers = activity.peekAnswers.isEmpty ? 0 : Self.peekAnswerRowHeight
            geometry = IslandGeometry(width: notch.width + 2 * Self.peekWing, height: h + 48 + answers, topRadius: 8, bottomRadius: 24, shadow: 0.6)
        case .expanded(let page, let activity):
            let size = Self.expandedSize(for: page, activity: activity, notch: notch, openSize: openSize)
            return IslandGeometry(width: size.width, height: size.height, topRadius: 10, bottomRadius: 32, shadow: 1)
        }
        if hover == .inside {
            geometry.width += Self.breathingGrow.width
            geometry.height += Self.breathingGrow.height
            geometry.bottomRadius += 2
        }
        if presentation.bubble != nil {
            geometry.bubble = BubbleGeometry(besideWidth: geometry.width, notch: notch)
            if hover == .onBubble { geometry.bubble?.diameter += Self.breathingGrow.height }
        }
        return geometry
    }

    /// The shape the island has once it is at rest, which is what the pointer is measured against. It
    /// keeps the pointer's foothold until a page that reaches the pointer is in its place.
    public func restingGeometry(for model: IslandModel) -> IslandGeometry {
        var geometry = geometry(for: model.presentation, hover: model.hover)
        if case .onFoothold(let foothold) = model.pointer, model.pageSwipe != .idle || !geometry.reaches(foothold) {
            geometry.foothold = foothold
        }
        return geometry
    }

    /// How far apart the open pages are while they slide, from middle to middle: the widest page's
    /// width, so a page in its place never shows another beside it.
    public static func pageDistance(notch: NotchMetrics, openSize: OpenSize = .standard) -> Double {
        templates.map { expandedSize(for: $0, notch: notch, openSize: openSize).width }.max() ?? 0
    }

    /// The open island's shape while pages slide through it. It goes from one page's shape to the
    /// next one's as far as the pages have gone, and stays as it is past the last one.
    public func geometry(for presentation: Presentation, sliding slide: PageSlide) -> IslandGeometry {
        func shape(at place: Int) -> IslandGeometry {
            guard place != 0 else { return geometry(for: presentation) }
            guard let page = slide.beside.first(where: { $0.place == place }) else { return shape(at: place - place.signum()) }
            return geometry(for: .expanded(page: page.page, activity: page.activity))
        }
        // The place now in the middle of the island.
        let middle = -slide.offset
        let left = Int(middle.rounded(.down))
        var result = shape(at: left)
        let next = shape(at: left + 1)
        let share = middle - Double(left)
        // Open pages differ only in size.
        result.width += (next.width - result.width) * share
        result.height += (next.height - result.height) * share
        return result
    }

    private var compactRadius: Double { (notch.height * 0.42).rounded() }

    // MARK: - Page buttons

    public static let pageButtonWidth = 18.0
    public static let maximumPageButtons = 5
    /// Space between the last page button and the right edge of the narrowest page.
    public static let pageButtonEdgeInset = 12.0
    /// The least space between the first page button and the notch.
    public static let pageButtonNotchClearance = 8.0

    /// How many page buttons, the overflow menu included, fit in the right wing of the
    /// narrowest page. Every page uses this count, so buttons never jump between pages. Pages are
    /// never narrower than `minimumExpandedWidth`, so there is always at least one.
    public static func pageButtonSlots(notch: NotchMetrics, openSize: OpenSize = .standard) -> Int {
        let room = (narrowestPageWidth(notch: notch, openSize: openSize) - notch.width) / 2 - pageButtonEdgeInset - pageButtonNotchClearance
        // The epsilon keeps an exact fit from rounding down to one fewer.
        return max(0, min(maximumPageButtons, Int((room / pageButtonWidth + 1e-9).rounded(.down))))
    }

    private static func narrowestPageWidth(notch: NotchMetrics, openSize: OpenSize) -> Double {
        templates.map { expandedSize(for: $0, notch: notch, openSize: openSize).width }.min() ?? 0
    }

    /// Space between the last page button and the right edge of a page `pageWidth` wide. Every
    /// page is centred on the notch, so a wider page leaves more: the buttons are where the
    /// narrowest page puts them, and stay under the pointer when the page changes.
    public static func pageButtonTrailingInset(pageWidth: Double, notch: NotchMetrics, openSize: OpenSize = .standard) -> Double {
        pageButtonEdgeInset + (pageWidth - narrowestPageWidth(notch: notch, openSize: openSize)) / 2
    }

    /// Of `pageCount` pages, how many get a button of their own, and whether the rest are
    /// listed in an overflow menu that takes the last slot. One page shows nothing.
    public static func pageButtonSplit(pageCount: Int, slots: Int) -> (direct: Int, overflow: Bool) {
        guard pageCount > 1, slots > 0 else { return (0, false) }
        if pageCount <= slots { return (pageCount, false) }
        return (slots - 1, true)
    }

    /// The x range the page buttons take on a page `pageWidth` wide, from its left edge.
    public static func pageButtonRow(pageWidth: Double, pageCount: Int, notch: NotchMetrics,
                                     openSize: OpenSize = .standard) -> ClosedRange<Double> {
        let split = pageButtonSplit(pageCount: pageCount, slots: pageButtonSlots(notch: notch, openSize: openSize))
        let count = Double(split.direct + (split.overflow ? 1 : 0))
        let maxX = pageWidth - pageButtonTrailingInset(pageWidth: pageWidth, notch: notch, openSize: openSize)
        return (maxX - count * pageButtonWidth)...maxX
    }

    /// How wide the open island's header label may be, starting `inset` from the page's left edge.
    /// On a notched display the label stays in the left wing and ends at the hardware notch, so
    /// a long title truncates there instead of running under it. On a display without a notch
    /// it runs up to the page buttons, keeping their clearance.
    public static func headerLabelWidth(pageWidth: Double, pageCount: Int, notch: NotchMetrics,
                                        openSize: OpenSize = .standard, inset: Double) -> Double {
        let untilButtons = pageButtonRow(pageWidth: pageWidth, pageCount: pageCount, notch: notch, openSize: openSize).lowerBound
            - pageButtonNotchClearance - inset
        let untilNotch = notch.hasNotch ? (pageWidth - notch.width) / 2 - inset : untilButtons
        return max(0, min(untilButtons, untilNotch))
    }

    /// At rest the island sits exactly under the hardware notch, which hides it; on displays
    /// without a notch it is a thin sliver that still catches the pointer.
    private var dormant: IslandGeometry {
        if notch.hasNotch {
            return IslandGeometry(width: notch.width, height: notch.height, topRadius: 0, bottomRadius: 8)
        }
        return IslandGeometry(width: 116, height: 6, topRadius: 0, bottomRadius: 3)
    }
}
