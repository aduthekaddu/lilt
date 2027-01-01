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

    /// Beside an island of this width, on its right side.
    init(besideWidth width: Double, notch: NotchMetrics) {
        let diameter = Self.diameter(notch: notch)
        self.init(x: width / 2 + Self.gap + diameter / 2, y: notch.height / 2, diameter: diameter)
    }

    /// Beside an island of this width, on its left side.
    init(besideLeftOfWidth width: Double, notch: NotchMetrics) {
        let diameter = Self.diameter(notch: notch)
        self.init(x: -(width / 2 + Self.gap + diameter / 2), y: notch.height / 2, diameter: diameter)
    }

    init(x: Double, y: Double, diameter: Double) {
        self.x = x
        self.y = y
        self.diameter = diameter
    }

    /// Where the right bubble is while no activity needs it: out of sight behind the right wing.
    public static func tucked(behind island: IslandGeometry, notch: NotchMetrics) -> BubbleGeometry {
        let diameter = min(Self.diameter(notch: notch), island.height)
        return BubbleGeometry(x: min(notch.width, island.width - 2 * diameter) / 2 + diameter / 2,
                              y: min(notch.height, island.height) / 2, diameter: diameter)
    }

    /// Where the left bubble is while no activity needs it: out of sight behind the left wing.
    public static func tuckedLeft(behind island: IslandGeometry, notch: NotchMetrics) -> BubbleGeometry {
        let diameter = min(Self.diameter(notch: notch), island.height)
        return BubbleGeometry(x: -(min(notch.width, island.width - 2 * diameter) / 2 + diameter / 2),
                              y: min(notch.height, island.height) / 2, diameter: diameter)
    }
}

/// A patch of the open island around a pointer that lies where a page brought in by a swipe does not
/// reach. It keeps the pointer on the island, so the next swipe does not go to the app underneath.
public struct Foothold: Equatable, Sendable {
    public static let side = 24.0
    /// How far fingers that land on a trackpad can move the pointer. A page that ends closer to it does not
    /// reach it: the next swipe could begin off the page.
    public static let drift = 3.0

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
    /// The second activity's bubble on the right, or nil when the island shows at most one.
    public var bubble: BubbleGeometry?
    /// The third activity's bubble on the left, or nil when fewer than three run or dual bubbles are off.
    public var leftBubble: BubbleGeometry?
    /// The pointer's foothold beside the open page (`IslandLayout.restingGeometry`).
    public var foothold: Foothold?

    public init(width: Double, height: Double, topRadius: Double, bottomRadius: Double, shadow: Double = 0, opacity: Double = 1,
                bubble: BubbleGeometry? = nil, leftBubble: BubbleGeometry? = nil) {
        self.width = width
        self.height = height
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        self.shadow = shadow
        self.opacity = opacity
        self.bubble = bubble
        self.leftBubble = leftBubble
    }
}

public struct IslandLayout: Equatable, Sendable {
    public var notch: NotchMetrics
    public var openSize: OpenSize
    public var showsProgressLine: Bool

    public init(notch: NotchMetrics, openSize: OpenSize = .standard, showsProgressLine: Bool = false) {
        self.notch = notch
        self.openSize = openSize
        self.showsProgressLine = showsProgressLine
    }

    /// How much taller the closed island is with a progress line: under the notch, which would cover the line.
    public static let progressLineRoom = 4.0

    /// Whether the closed island draws a line for this activity.
    public func progressLine(for activity: Activity) -> ProgressLine? {
        showsProgressLine ? activity.content.progressLine : nil
    }

    /// Wing width beside the notch for each compact template. Wings are symmetric so the
    /// island stays centred on the notch; templates use fixed sizes so updates never resize it.
    public static func wing(for template: ActivityContent.Template) -> Double {
        switch template {
        case .nowPlaying: 44
        case .shelf: 50
        case .timer: 62
        case .battery: 54
        case .devices: 54
        case .generic: 58
        case .agents: 64
        case .clipboard, .vitals: 50
        case .files: 50
        }
    }

    public static let hudWing: Double = 104
    public static let peekWing: Double = 112
    public static let breathingGrow = (width: 12.0, height: 3.0)
    /// Duo split view dimensions at the Standard open size.
    public static let duoPage = (width: 540.0, body: 114.0)

    /// Size of the panel that hosts the island: the largest shape plus room for shadow and overshoot.
    /// It is measured at the largest open size whatever the setting, so changing it never resizes the panel.
    public var canvasSize: (width: Double, height: Double) {
        // These have rows of their own below what every page of their kind shows.
        let largest = Self.templates.map { Self.expandedSize(for: $0, notch: notch, openSize: .large) }
            + [
                Self.expandedSize(for: .generic, notch: notch, openSize: .large, rows: Self.progressRowHeight + Self.actionRowHeight),
                Self.expandedSize(for: .nowPlaying, notch: notch, openSize: .large, rows: Self.lyricsRowHeight),
                Self.expandedSize(for: .devices, notch: notch, openSize: .large, rows: Self.deviceRowHeight + Self.deviceRowGap + Self.listeningRowHeight),
                Self.expandedSize(for: .duo("a", "b"), activity: nil, notch: notch, openSize: .large),
            ]
        let widest = max(largest.map(\.width).max() ?? 0, notch.width + 2 * AgentPeek.wing)
        let tallest = largest.map(\.height).max() ?? 0
        // An agent's longest question is taller than the pages. Below it the room is for the shadow alone.
        return (widest * 1.1 + 64, max(tallest * 1.1 + 56, notch.height + AgentPeek.tallest + 48))
    }

    /// Every kind of open page: home (`nil`) and one per template.
    public static let templates: [ActivityContent.Template?] = [nil] + ActivityContent.Template.allCases.map { $0 }

    /// The open island's size for a page. The shell and the content laid out inside it both use this.
    public static func expandedSize(for page: ExpandedPage, activity: Activity?, notch: NotchMetrics,
                                    openSize: OpenSize = .standard) -> (width: Double, height: Double) {
        if case .duo = page {
            let width = openSize.scale(duoPage.width).rounded()
            let height = notch.height + openSize.scale(pageTop + duoPage.body + pageBottom).rounded()
            return (max(width, minimumExpandedWidth(notch: notch, openSize: openSize)), height)
        }
        return expandedSize(for: template(of: page, activity), notch: notch, openSize: openSize, rows: rows(of: activity))
    }

    /// How tall the body of a page is laid out at the Standard size. It ends where its content does, so
    /// `pageBottom` is all the space below it.
    public static func bodyHeight(for page: ExpandedPage, activity: Activity?) -> Double {
        if case .duo = page { return duoPage.body }
        return openPage(for: template(of: page, activity)).body + rows(of: activity)
    }

    private static func template(of page: ExpandedPage, _ activity: Activity?) -> ActivityContent.Template? {
        page == .dropZone ? .shelf : activity?.content.template
    }

    /// What an activity shows below what every page of its kind has: a generic one's progress and buttons, a
    /// song's words.
    private static func rows(of activity: Activity?) -> Double {
        switch activity?.content {
        case .generic(let content): (content.progress == nil ? 0 : progressRowHeight) + (content.actions.isEmpty ? 0 : actionRowHeight)
        case .nowPlaying(let content): content.lyrics.isOpen ? lyricsRowHeight : 0
        case .devices(let board):
            Double(board.rows.devices.count - 1) * (deviceRowHeight + deviceRowGap) + (board.listening == nil ? 0 : listeningRowHeight)
        default: 0
        }
    }

    public static func expandedSize(for template: ActivityContent.Template?, notch: NotchMetrics,
                                    openSize: OpenSize = .standard) -> (width: Double, height: Double) {
        expandedSize(for: template, notch: notch, openSize: openSize, rows: 0)
    }

    /// The header is as tall as the notch at every open size. Below it everything scales, and the
    /// outline is rounded to whole points.
    private static func expandedSize(for template: ActivityContent.Template?, notch: NotchMetrics, openSize: OpenSize,
                                     rows: Double) -> (width: Double, height: Double) {
        let page = openPage(for: template)
        let width = openSize.scale(page.width).rounded()
        let height = notch.height + openSize.scale(pageTop + page.body + rows + pageBottom).rounded()
        // Beside a very wide notch, keep room for one page button (the overflow menu) in each wing.
        return (max(width, minimumExpandedWidth(notch: notch, openSize: openSize)), height)
    }

    // The open page's measures are those of the Standard size; `OpenSize.scale` gives the others.

    /// Space beside the page's body.
    public static let pageInset = 22.0
    /// Space between the header and the body.
    public static let pageTop = 6.0
    /// Space under the body, the same on every page.
    public static let pageBottom = 14.0
    /// A generic activity's progress bar with the gap above it.
    public static let progressRowHeight = 17.0
    /// A generic activity's row of action buttons with the gap above it.
    public static let actionRowHeight = 38.0
    /// The cover, the position and the buttons of the Now Playing page.
    public static let playerHeight = 130.0
    /// The words of a song, five or six lines of them, with the gap above.
    public static let lyricsRowHeight = 178.0

    /// The rings of the devices, with what is left and whose they are below.
    public static let deviceRowHeight = 92.0, deviceRowGap = 12.0
    /// How much the headphones let in, with the gap above.
    public static let listeningRowHeight = 38.0
    /// What a pop-up with battery rings drops below the notch.
    public static let devicePeekHeight = 62.0

    /// What a pop-up drops below the notch, without buttons.
    static func peekRoom(for activity: Activity) -> Double {
        if case .devices = activity.content { devicePeekHeight } else { 48 }
    }

    /// The agents' page, which an agent's piece shows whole.
    static var agentPage: (width: Double, body: Double) { openPage(for: .agents) }

    /// How wide a page is, and how tall its body is laid out.
    private static func openPage(for template: ActivityContent.Template?) -> (width: Double, body: Double) {
        switch template {
        // The cover, the position and the buttons.
        case .nowPlaying: (430, playerHeight)
        // A line of words, and tiles that hold a thumbnail and up to two lines of the file's name.
        case .shelf: (430, 110)
        // The ring, whose line reaches 2.5 pt below its frame.
        case .timer: (390, 54.5)
        case .battery: (370, 52)
        // The symbol and the words beside it.
        case .generic: (390, 40)
        // Who works on what, the stage, and the score with the buttons.
        case .agents: (520, 188)
        // Mode/search bar and rich clipboard cards or inline scratchpad.
        case .clipboard: (460, 142)
        // Up to six rings beside each other.
        case .devices: (440, deviceRowHeight)
        // The picture, and beside it what is done with it and three buttons.
        case .files: (480, 110)
        // Four meters with their last minute, then three apps beside three facts.
        case .vitals: (500, 142)
        // Pip, greeting, quick timers, and Focus/Stay Awake/Custom command strip.
        case nil: (450, 86)
        }
    }

    /// The narrowest open island that still fits one page button beside the notch.
    public static func minimumExpandedWidth(notch: NotchMetrics, openSize: OpenSize = .standard) -> Double {
        notch.width + 2 * (openSize.scale(pageButtonEdgeInset + pageButtonWidth) + pageButtonNotchClearance)
    }

    /// `hover` is the part of the closed island under the pointer, which grows a little. The
    /// island pushes its bubbles along as it grows; a hovered bubble grows where it is, so it never
    /// moves away from the pointer that is on it.
    /// `pull` is how far two fingers have pulled the island down, or pushed it up (`IslandModel.pull`).
    public func geometry(for presentation: Presentation, hover: Pointer = .outside, pull: Double = 0) -> IslandGeometry {
        let h = notch.height
        var geometry: IslandGeometry
        switch presentation {
        case .hidden:
            geometry = dormant
            geometry.opacity = 0
            return geometry
        case .dormant:
            geometry = dormant
        case .compact(let primary, _, _):
            let wing = Self.wing(for: primary.content.template)
            let line = progressLine(for: primary) == nil ? 0 : Self.progressLineRoom
            geometry = IslandGeometry(width: notch.width + 2 * wing, height: h + line, topRadius: 6, bottomRadius: compactRadius + line / 2)
        case .hud:
            geometry = IslandGeometry(width: notch.width + 2 * Self.hudWing, height: h, topRadius: 6, bottomRadius: compactRadius)
        case .peek(let activity, _, _):
            let below = agentPeek(activity)?.height ?? Self.peekRoom(for: activity) + (activity.peekAnswers.isEmpty ? 0 : Self.peekAnswerRowHeight)
            geometry = IslandGeometry(width: notch.width + 2 * Self.peekWing(for: activity), height: h + below, topRadius: 8, bottomRadius: 24, shadow: 0.6)
        case .expanded(let page, let activity, _):
            let size = Self.expandedSize(for: page, activity: activity, notch: notch, openSize: openSize)
            geometry = IslandGeometry(width: size.width, height: size.height, topRadius: 10, bottomRadius: 32, shadow: 1)
            if pull < 0 {
                // Drawn up like a blind. The sides give less, so they do not cut into the page.
                geometry.height += pull
                geometry.width += pull / 2
            }
            return geometry
        }
        if hover == .inside {
            geometry.width += Self.breathingGrow.width
            geometry.height += Self.breathingGrow.height
            geometry.bottomRadius += 2
            if geometry.topRadius == 0 { geometry.topRadius = 4 }
        }
        if pull > 0 {
            // It hangs from the top edge like a drop: as far down as the fingers went, and rounder.
            geometry.height += pull
            geometry.width += pull * 0.7
            geometry.topRadius = max(6, geometry.topRadius)
            geometry.bottomRadius = min(32, geometry.bottomRadius + pull / 2)
            geometry.shadow = max(geometry.shadow, min(1, pull / 50))
        } else if pull < 0 {
            switch presentation {
            case .peek: geometry.height = max(h, geometry.height + pull)
            // It is as tall as the notch already.
            case .hud: geometry.width += pull / 2
            default: break
            }
        }
        if presentation.bubble != nil {
            geometry.bubble = BubbleGeometry(besideWidth: geometry.width, notch: notch)
            if hover == .onBubble { geometry.bubble?.diameter += Self.breathingGrow.height }
        }
        if presentation.leftBubble != nil {
            geometry.leftBubble = BubbleGeometry(besideLeftOfWidth: geometry.width, notch: notch)
            if hover == .onLeftBubble { geometry.leftBubble?.diameter += Self.breathingGrow.height }
        }
        return geometry
    }

    /// The shape the island has once it is at rest, which is what the pointer is measured against, with the
    /// foothold the pointer is on. The host view knows where on it the pointer is, and so when a page reaches it.
    public func restingGeometry(for model: IslandModel) -> IslandGeometry {
        var geometry = geometry(for: model.presentation, hover: model.hover)
        if case .onFoothold(let foothold) = model.pointer { geometry.foothold = foothold }
        return geometry
    }

    /// How far apart the open pages are while they slide, from middle to middle: the widest page's
    /// width, so a page in its place never shows another beside it.
    public static func pageDistance(notch: NotchMetrics, openSize: OpenSize = .standard) -> Double {
        templates.map { expandedSize(for: $0, notch: notch, openSize: openSize).width }.max() ?? 0
    }

    /// How far apart the agents are while they slide through their page, from middle to middle.
    public static func agentDistance(openSize: OpenSize = .standard) -> Double {
        openSize.scale(openPage(for: .agents).body + pageBottom)
    }

    /// The agents' page: who is in front, the card below, and the faces of all of them beside both.
    public static let agentHeader = 38.0, agentGap = 8.0, agentFaces = 36.0, agentFacesGap = 12.0

    public enum AgentPart: Sendable { case name, card, faces }

    /// The part of the open agents' page at a point, counted from the island's middle and its top. Two fingers go from
    /// agent to agent over the card and the faces, and close the island over the name.
    public func agentPart(x: Double, y: Double) -> AgentPart {
        let page = Self.openPage(for: .agents)
        if y > notch.height, x > openSize.scale(page.width / 2 - Self.pageInset - Self.agentFaces - Self.agentFacesGap / 2) { return .faces }
        return y > notch.height + openSize.scale(Self.pageTop + Self.agentHeader + Self.agentGap / 2) ? .card : .name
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

    /// At the Standard size, like the edge inset below.
    public static let pageButtonWidth = 18.0
    public static let maximumPageButtons = 5
    /// Space between the last page button and the right edge of the narrowest page.
    public static let pageButtonEdgeInset = 12.0
    /// The least space between the first page button and the notch, at every open size.
    public static let pageButtonNotchClearance = 8.0

    /// How many page buttons, the overflow menu included, fit in the right wing of the
    /// narrowest page. Every page uses this count, so buttons never jump between pages. Pages are
    /// never narrower than `minimumExpandedWidth`, so there is always at least one.
    public static func pageButtonSlots(notch: NotchMetrics, openSize: OpenSize = .standard) -> Int {
        let room = (narrowestPageWidth(notch: notch, openSize: openSize) - notch.width) / 2
            - openSize.scale(pageButtonEdgeInset) - pageButtonNotchClearance
        // The epsilon keeps an exact fit from rounding down to one fewer.
        return max(0, min(maximumPageButtons, Int((room / openSize.scale(pageButtonWidth) + 1e-9).rounded(.down))))
    }

    private static func narrowestPageWidth(notch: NotchMetrics, openSize: OpenSize) -> Double {
        templates.map { expandedSize(for: $0, notch: notch, openSize: openSize).width }.min() ?? 0
    }

    /// Space between the last page button and the right edge of a page `pageWidth` wide. Every
    /// page is centred on the notch, so a wider page leaves more: the buttons are where the
    /// narrowest page puts them, and stay under the pointer when the page changes.
    public static func pageButtonTrailingInset(pageWidth: Double, notch: NotchMetrics, openSize: OpenSize = .standard) -> Double {
        openSize.scale(pageButtonEdgeInset) + (pageWidth - narrowestPageWidth(notch: notch, openSize: openSize)) / 2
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
        let right = pageWidth - pageButtonTrailingInset(pageWidth: pageWidth, notch: notch, openSize: openSize)
        let slots = pageButtonSlots(notch: notch, openSize: openSize)
        let start = right - Double(slots) * openSize.scale(pageButtonWidth)
        return start...(start + count * openSize.scale(pageButtonWidth))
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
