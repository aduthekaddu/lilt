import Foundation

/// Timing and interaction preferences the reducer needs. Defaults are tuned by hand
/// against captures of the shipping apps (see docs/research).
public struct IslandBehavior: Equatable, Sendable {
    public var expandOnHover: Bool
    /// How long the pointer must rest on the island before it opens (see `HoverIntent`).
    public var hoverDelay: TimeInterval
    public var collapseDelay: TimeInterval
    public var hudDuration: TimeInterval
    public var peekDuration: TimeInterval
    public var haptics: Bool
    /// Keep showing HUDs while a fullscreen app suppresses the island.
    public var hudsInFullscreen: Bool
    /// Two-finger vertical swipes open and dismiss.
    public var swipeGestures: Bool
    /// Two-finger sideways swipes change the open island's page.
    public var swipeBetweenPages: Bool
    /// VoiceOver is on (`ExpansionOrigin.takesKeyboardFocus`).
    public var voiceOver: Bool
    /// Show a third live activity in a bubble beside the left wing.
    public var dualBubbles: Bool
    /// Holding this key with the pointer on the closed island takes it out of the way (`Suppression.steppedAside`).
    public var stepAside: StepAsideKey
    /// A pointer thrown against the top edge of the screen has to rest longer (`HoverIntent.topEdge`).
    public var guardsTopEdge: Bool
    /// Show the first two activities side by side where the island would open on the page of one of them.
    public var autoDuo: Bool
    /// Which parts are on, and how the user arranged their pages.
    public var toolbox: Toolbox

    public static let hoverDelayRange: ClosedRange<TimeInterval> = 0.15...1.0

    public init(expandOnHover: Bool = true, hoverDelay: TimeInterval = 0.35, collapseDelay: TimeInterval = 0.3,
                hudDuration: TimeInterval = 1.5, peekDuration: TimeInterval = 2.8, haptics: Bool = true,
                hudsInFullscreen: Bool = true, swipeGestures: Bool = true, swipeBetweenPages: Bool = true,
                voiceOver: Bool = false, dualBubbles: Bool = true, autoDuo: Bool = false,
                stepAside: StepAsideKey = .none, guardsTopEdge: Bool = false, toolbox: Toolbox = Toolbox()) {
        self.expandOnHover = expandOnHover
        self.hoverDelay = hoverDelay
        self.collapseDelay = collapseDelay
        self.hudDuration = hudDuration
        self.peekDuration = peekDuration
        self.haptics = haptics
        self.hudsInFullscreen = hudsInFullscreen
        self.swipeGestures = swipeGestures
        self.swipeBetweenPages = swipeBetweenPages
        self.voiceOver = voiceOver
        self.dualBubbles = dualBubbles
        self.autoDuo = autoDuo
        self.stepAside = stepAside
        self.guardsTopEdge = guardsTopEdge
        self.toolbox = toolbox
    }
}

/// The key that makes the closed island give way to what is under it.
public enum StepAsideKey: String, Sendable, CaseIterable, Codable {
    case none, option, control, command
}

public enum Suppression: String, Sendable, CaseIterable, Codable {
    case fullscreen, userHidden, noDisplay
    /// Nobody can see the island (`WakeCycle.isResting`).
    case asleep
    /// The user holds the key that lets them reach the menu bar under the island (`IslandBehavior.stepAside`).
    case steppedAside
}

/// Where the pointer is: off the island, on it, or on a bubble beside its right or left wing.
public enum Pointer: Equatable, Sendable {
    case outside, inside, onBubble, onLeftBubble
    /// On the patch that a swipe left it where the open page does not reach. As good as on the page.
    case onFoothold(Foothold)
}

public enum ExpandedPage: Hashable, Sendable {
    case home
    case activity(ActivityID)
    /// Two live activities shown side by side.
    case duo(ActivityID, ActivityID)
    /// Shown while files are dragged over the island.
    case dropZone
    /// The quick line, typed into in Home's place. Only the user opens it: the island never comes back to it by
    /// itself, since it takes the keyboard.
    case line

    public func contains(_ id: ActivityID) -> Bool {
        switch self {
        case .activity(let pageID): pageID == id
        case .duo(let first, let second): first == id || second == id
        case .home, .dropZone, .line: false
        }
    }
}

public enum ExpansionOrigin: String, Sendable {
    case hover, click, swipe, command, shortcut, accessibility
    /// Dragged files opened the drop zone. `drop` once they have landed.
    case drag, drop

    /// Whether an island opened for this reason has the keyboard, so Escape can close it.
    /// A click, the shortcut and an accessibility press are deliberate. Hover, a swipe, dropped
    /// files and a script (`lilt open` or `lilt toggle`, both `.command`) leave typing in the front
    /// app, except while VoiceOver is on: its cursor cannot reach the island without the keyboard.
    /// During a drag the keyboard stays with the app the files come from.
    public func takesKeyboardFocus(voiceOver: Bool) -> Bool {
        switch self {
        case .click, .shortcut, .accessibility: true
        case .hover, .swipe, .command, .drop: voiceOver
        case .drag: false
        }
    }
}

public enum Expansion: Equatable, Sendable {
    case collapsed
    case expanded(page: ExpandedPage, origin: ExpansionOrigin)

    public var page: ExpandedPage? {
        if case .expanded(let page, _) = self { return page }
        return nil
    }
}

public enum HUDKind: String, Sendable, Codable, CaseIterable {
    case volume, brightness, keyboardBrightness

    /// The Brightness switch covers both the display and the keyboard.
    var part: LiltPart {
        switch self {
        case .volume: .volume
        case .brightness, .keyboardBrightness: .brightness
        }
    }
}

public struct HUDState: Equatable, Sendable {
    public var kind: HUDKind
    public var level: Double
    public var isMuted: Bool
    /// Output device or display name, shown when it is not the default.
    public var target: String?
    /// Set by a key pressed against the limit, which changed nothing.
    public var stretch: HUDStretch?

    public init(kind: HUDKind, level: Double, isMuted: Bool = false, target: String? = nil, stretch: HUDStretch? = nil) {
        self.kind = kind
        self.level = min(1, max(0, level))
        self.isMuted = isMuted
        self.target = target
        self.stretch = stretch
    }
}

extension HUDState {
    /// Device or display name to render in HUD views when the target is not the built-in default.
    public var targetBadge: String? {
        guard let raw = target?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let folded = raw.lowercased()
        switch kind {
        case .volume:
            if Self.isBuiltInSpeaker(folded) { return nil }
        case .brightness:
            if folded.hasPrefix("built-in") || folded == "color lcd" { return nil }
        case .keyboardBrightness:
            if folded.hasPrefix("built-in") || folded == "internal keyboard" { return nil }
        }
        return raw
    }

    /// Tabular numeric readout for the HUD bar, or "Muted" when audio is muted.
    public var percentageText: String {
        isMuted ? "Muted" : "\(Int((level * 100).rounded()))%"
    }

    /// What VoiceOver reads, matching the bar and any non-default target:
    /// "Volume, 56 percent", "Volume, AirPods Pro, 56 percent", or "Volume, muted".
    public var spokenDescription: String {
        let name = switch kind {
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .keyboardBrightness: "Keyboard brightness"
        }
        let subject = targetBadge.map { "\(name), \($0)" } ?? name
        return isMuted ? "\(subject), muted" : "\(subject), \(Int((level * 100).rounded())) percent"
    }

    private static func isBuiltInSpeaker(_ folded: String) -> Bool {
        if ["built-in output", "internal speakers", "built-in speakers"].contains(folded) { return true }
        guard folded.hasSuffix(" speakers") else { return false }
        let prefix = String(folded.dropLast(" speakers".count))
        return ["macbook", "macbook air", "macbook pro", "imac", "mac mini", "mac studio", "mac pro"].contains(prefix)
    }
}

public enum TimerSlot: Hashable, Sendable {
    case collapse
    case hud
    case header
    case peek
    /// Two fingers holding the open page have been silent for long, or the page has settled.
    case pageSwipe, agentSwipe
    /// Two fingers pulling the island down or pushing it up have been silent for long.
    case pull
    case expiry(ActivityID)
}

/// A scheduled timer. Only the newest token per slot is live; older ones are ignored when they fire.
public struct TimerToken: Hashable, Sendable {
    public let slot: TimerSlot
    public let serial: UInt64
}

/// A swipe that is over as soon as it is recognised. Only up and down do anything: a sideways
/// gesture moves the pages with the fingers (`PageSwipe`).
public enum SwipeDirection: String, Sendable {
    case up, down, left, right
}

public enum IslandCommand: String, Sendable, Codable {
    case expand, collapse, toggle, pin, unpin, togglePin
}

/// What the trackpad and the speaker answer with. Each can be off without the other.
public enum HapticKind: String, Sendable {
    case expand, collapse, pageTurn, alert, approve, deny, poke, drop, levelEdge, pin
    /// An alert whose source plays a sound of its own.
    case voicedAlert
}

/// A control of the open page that the keys can be on.
public enum PageControl: Equatable, Sendable {
    /// The action button with this id.
    case action(String)
    /// The slider for the size of a video, moved to the size that Return makes. Nil while it is at the size the video has.
    case size(Int64?)
}

public enum IslandEvent: Equatable, Sendable {
    case pointerEntered
    /// The pointer came onto the bubble beside the right wing.
    case pointerEnteredBubble
    /// The pointer came onto the bubble beside the left wing.
    case pointerEnteredLeftBubble
    /// The pointer lay still on the page as a swipe let go of it. The page now in front does not reach the
    /// pointer, or its outline is not back there yet.
    case pointerOnFoothold(Foothold)
    case pointerExited
    /// The open page became smaller, or another took its place, and no longer reaches a pointer that lay still on it.
    case pointerLeftBehind
    /// The pointer moved onto the island and came to rest on it (`HoverIntent`).
    case pointerRested
    /// A menu opened from the island started (true) or finished (false) tracking. The island
    /// stays open meanwhile, since reaching a menu row can take the pointer off it, and after it
    /// closes until the pointer comes back and leaves again (`IslandModel.isHeldAfterMenu`). The
    /// host reports where the pointer is (a reconcile) before it sends `false`.
    case menuTracking(Bool)
    /// The user started (true) or finished (false) typing on the open page, such as a timer's
    /// name. The island stays open meanwhile, since keys typed after it closed would go to the
    /// app in front.
    case editing(Bool)
    /// A primary click on the island's own surface (not on a control inside it). Opens the closed
    /// island and closes the open one, except just after a hover opened it (`hoverConfirmDuration`).
    case clicked
    /// A primary click or an accessibility press on the right bubble. Opens the page of the activity in it.
    case clickedBubble
    /// A primary click or an accessibility press on the left bubble. Opens the page of the activity in it.
    case clickedLeftBubble
    case clickedOutside
    /// The peek's close button. The activity stays, and its next alert peeks again.
    case dismissPeek
    case swipe(SwipeDirection)
    /// Two fingers have pulled the island down this many points, or pushed it up when negative, and not yet
    /// far enough for a swipe. 0 when they lift.
    case pull(Double)
    /// Two fingers on the open island, moving in any direction.
    case pageSwipe(PageSwipe.Touch)
    case agentSwipe(AgentSwipe.Touch)
    /// Toggle Duo split view for the top two live activities.
    case toggleDuo
    /// The user chose an agent on the agents' page, whose card is drawn `drawn` places below its own.
    case showAgent(AgentSessionKey, drawn: Double)
    case escape
    case upsert(Activity, alert: Bool)
    case end(ActivityID)
    /// The activity was pulled out of the island and floats now (`PieceMotion`).
    case float(ActivityID)
    /// It is back in.
    case dock(ActivityID)
    case hud(HUDState)
    case timerFired(TimerToken)
    case suppress(Suppression, Bool)
    case command(IslandCommand)
    /// The optional keyboard shortcut. Opens and closes like a command, but opening takes the keyboard.
    case shortcut
    /// The keyboard shortcut of one page. Goes there from anywhere, and closes the island that is already there, unless
    /// the keys also changed what the page shows.
    case pageShortcut(ExpandedPage, closes: Bool = true)
    /// An accessibility client pressed the closed island. Opens it and takes the keyboard.
    /// A second press does not close it, so a control inside the open island keeps its own action.
    case accessibilityPress
    /// The user asked for the quick line, on Home or with Command-K. It opens ready to type.
    case openLine
    /// The quick line's own keyboard shortcut: opens it from anywhere, and closes it again.
    case lineShortcut
    case selectPage(ExpandedPage)
    /// A key stepped to the next or previous open page.
    case stepPage(forward: Bool)
    /// A key moved to the next or the previous of the open page's controls.
    case selectAction(forward: Bool)
    /// A key moved the size slider that `selectAction` reached.
    case stepSize(larger: Bool)
    /// VoiceOver moved the size slider, which needs no keys. They go on from there.
    case moveSize(larger: Bool)
    case shelfSelection(ShelfSelection.Action)
    /// A key pressed the action button that `selectAction` reached, or took the size of its slider.
    case pressSelectedAction
    /// A number key pressed the open page's action button at this zero-based index.
    case pressAction(index: Int)
    /// Pins or unpins the open island so pointer exit and outside clicks do not collapse it.
    case togglePin
    case setPinned(Bool)
    case setBehavior(IslandBehavior)
    /// Files are being dragged over the island.
    case dragEntered
    case dragExited
    /// The app accepted dropped files (and has already published them).
    case dropped
    /// The drag session is over, dropped or cancelled. AppKit may send this after `dropped`,
    /// or instead of `dragExited` when a drag is cancelled over the island.
    case dragEnded
}

extension IslandEvent {
    /// The user chose the page or the agent to go to.
    public var isTurn: Bool {
        switch self {
        case .selectPage, .stepPage, .showAgent, .pageShortcut, .openLine, .lineShortcut: true
        default: false
        }
    }
}

public enum IslandEffect: Equatable, Sendable {
    case schedule(TimerToken, after: TimeInterval)
    case cancel(TimerSlot)
    /// The trackpad and the speaker answer, each if the user wants it to.
    case feedback(HapticKind)
    /// Watch for clicks outside the island; only needed while it is expanded.
    case watchOutsideClicks(Bool)
    /// Become the key window without activating Lilt, so Escape reaches the island.
    case claimKeyboardFocus
    /// Give up key status. The app in front, which stayed active, has the keyboard again.
    case releaseKeyboardFocus
    /// The page being typed on was left while the island stays open. Its field may still slide out of view,
    /// so it gives the keys back to the island, and keeps what was typed.
    case endEditing
    /// The keyboard pressed this action of this activity.
    case performAction(ActivityID, String)
    /// The keyboard chose this size, in bytes, for the video of this activity.
    case resizeFile(ActivityID, Int64)
    /// An activity that floats has news, which its piece shows instead of a peek, and what is felt and heard of it if
    /// the piece is not hidden.
    case alertPiece(ActivityID, HapticKind?)
    /// A horizontal swipe on the closed Now Playing wings requested next or previous track.
    case mediaSkip(next: Bool)
}

/// The whole island state. `reduce` is the only way it changes, and `presentation`
/// is derived from it, never stored.
public struct IslandModel: Equatable, Sendable {
    public private(set) var activities = ActivityStore()
    public private(set) var hud: HUDState?
    public private(set) var peek: ActivityID?
    private var openPages: [ExpandedPage]?
    private var headerID: ActivityID?
    public var headerAlert: Activity? { headerID.flatMap(alertActivity) }

    private struct Ring: Equatable, Sendable {
        let start: Date
        var timers: [ActivityID]
    }
    private var ring: Ring?

    public private(set) var pointer: Pointer = .outside
    public private(set) var expansion: Expansion = .collapsed
    public private(set) var suppressions: Set<Suppression> = []
    public private(set) var behavior: IslandBehavior
    public private(set) var timers: [TimerSlot: UInt64] = [:]
    public private(set) var isDragging = false
    /// The page the user was last on when the island closed, reopened if the island opens again soon.
    public private(set) var lastPage: PageMemory?
    /// The page the open island was opened on, or that the user chose or dropped files on since.
    /// It becomes `lastPage`. A page the island falls back to by itself is not put here.
    private var viewedPage: ExpandedPage?
    /// Activities that started or alerted while the island was closed and have not been opened since.
    private var newActivities: Set<ActivityID> = []
    /// Activities whose peek stays (`Activity.holdsPeek`) and that the user has neither dismissed
    /// nor opened, oldest first. The most urgent of them peeks whenever the island is closed and shown.
    private var heldPeeks: [ActivityID] = []
    /// What an activity asked when the user put its peek away or opened its page, and how many answers it
    /// waited for. News about something else does not bring the same question back.
    private var seenAsks: [ActivityID: SeenAsk] = [:]
    private struct SeenAsk: Equatable, Sendable { var asks: String; var waiting: Int }
    /// An urgent alert that came while the pointer was on a peek that waits. It peeks when the pointer leaves.
    private var deferredPeek: ActivityID?
    /// What the keyboard is on, on the open page, or the slider that VoiceOver moved without it.
    public private(set) var selectedControl: PageControl?
    /// What the next key is for. Nothing while the keys may be meant for the app in front.
    public var keyedControl: PageControl? { keysMayBeForOthers ? nil : selectedControl }
    /// The action button it is on.
    public var selectedAction: String? { if case .action(let id) = selectedControl { id } else { nil } }
    /// The size that the keyboard or VoiceOver moved the slider to, until it is made.
    public var wantedSize: Int64? { if case .size(let size) = selectedControl { size } else { nil } }
    public private(set) var shelfSelection = ShelfSelection()
    /// False after the island closes, or the user dismisses a peek, under the pointer, so resting
    /// there cannot open it until the pointer leaves and comes back.
    public private(set) var restCanOpen = true
    public private(set) var isMenuOpen = false
    /// True after a menu opened from the island closed with the pointer away from it (reaching a
    /// menu row can take the pointer off the island). The island then stays open, on whatever page
    /// the menu chose, until the pointer comes back and leaves again, or a normal close (a click
    /// outside, Escape, a swipe, a command).
    public private(set) var isHeldAfterMenu = false
    /// True while the user pinned the open island so pointer exit and clicks elsewhere keep it open.
    public private(set) var isPinned = false
    /// The sideways gesture on the open island, and the pages it slides.
    public private(set) var pageSwipe = PageSwipe.idle
    /// The upright gesture on the agents' page, and the agents it slides.
    public private(set) var agentSwipe = AgentSwipe.idle
    /// How far two fingers have pulled the island down, in points, or pushed it up when negative. The island gives
    /// way that much. Only while going on would do something, so 0 for an island at rest.
    public private(set) var pull = 0.0
    /// The agent the user went to while the island is open. The closed island shows the one `AgentLedger` puts in front.
    private var viewedAgent: AgentSessionKey?
    /// The agent the user writes to, when another one has asked since. That one comes once the words are gone.
    private var writtenToWhileAsked: AgentSessionKey?
    /// The page the user is typing on.
    private var editedPage: ExpandedPage?
    /// When resting on the island opened it, until it closes.
    private var hoverOpenedAt: Date?
    private var nextSerial: UInt64 = 1

    public static let maximumActivities = 64
    /// A click this soon after a hover opened the island was aimed at the closed one, so it
    /// confirms the open instead of closing it.
    public static let hoverConfirmDuration: TimeInterval = 0.7
    public static let pageMemoryDuration: TimeInterval = 5 * 60

    public struct PageMemory: Equatable, Sendable {
        public var page: ExpandedPage
        public var closedAt: Date
    }

    public init(behavior: IslandBehavior = IslandBehavior()) {
        self.behavior = behavior
    }

    public var isExpanded: Bool {
        if case .expanded = expansion { return true }
        return false
    }

    /// Whether `toggleDuo` does something. A pair stays open while a stopped timer in it can be undone, and always has a way out.
    public var canShowDuo: Bool { isDuo || duoPair != nil }

    /// Two activities to show side by side. One whose page is hidden is not half of a page either.
    private var duoPair: (primary: Activity, secondary: Activity)? {
        guard !behavior.toolbox.hidden.isEmpty else { return activities.duoPair }
        return ActivityStore(activities.housed.filter { !behavior.toolbox.hidesPage(of: $0) }).duoPair
    }

    public var isDuo: Bool {
        if case .duo? = expansion.page { return true }
        return false
    }

    /// Whether the user is typing on the open page.
    public var isEditing: Bool { editedPage != nil && editedPage == expansion.page }

    public var isSuppressed: Bool { !suppressions.isEmpty }

    /// Pages the expanded island can show, in display order.
    public var pages: [ExpandedPage] {
        openPages ?? behavior.toolbox.pages(of: activities.housed)
    }

    /// The pages two fingers go through. Two activities side by side are in the place of the first one and the quick line
    /// in Home's, also while they slide away.
    private var slidingPages: [ExpandedPage] {
        for page in [expansion.page].compactMap(\.self) + pageSwipe.beside {
            if page == .line { return pages.map { $0 == .home ? .line : $0 } }
            if case .duo(let first, _) = page, pageExists(page) { return pages.map { $0 == .activity(first) ? page : $0 } }
        }
        return pages
    }

    /// Timers set together can wake separately within the same countdown second.
    private mutating func includeInRing(_ activity: Activity, now: Date) {
        guard case .timer(let timer) = activity.content, timer.isFinished else {
            ring = nil
            return
        }
        if let previous = ring, (0..<1).contains(now.timeIntervalSince(previous.start)),
           !previous.timers.contains(activity.id) {
            ring?.timers.append(activity.id)
        } else {
            ring = Ring(start: now, timers: [activity.id])
        }
    }

    func alertActivity(_ id: ActivityID) -> Activity? {
        guard var activity = activities[id] else { return nil }
        if case .timer(var timer) = activity.content, timer.isFinished, let ring, ring.timers.contains(id) {
            let names = ring.timers.compactMap { id -> String? in
                guard case .timer(let other)? = activities[id]?.content, other.isFinished else { return nil }
                return other.label
            }
            if names.count > 1 {
                let rest = names.count == 2 ? names[1] : "\(names.count - 1) more timers"
                timer.groupTitle = "\(names[0]) and \(rest) are done"
                activity.content = .timer(timer)
            }
        }
        return activity
    }

    /// The pages sliding through the open island, or nil when the page it is on fills it.
    public var pageSlide: PageSlide? {
        pageSwipe.view.map { view in
            PageSlide(offset: view.offset, beside: view.beside.sorted { $0.key < $1.key }.map { place, page in
                switch page {
                case .activity(let id): PageSlide.Page(page: page, activity: shown(id), place: place)
                case .duo(let first, let second): PageSlide.Page(page: page, activity: shown(first), secondary: shown(second), place: place)
                case .home, .dropZone, .line: PageSlide.Page(page: page, activity: nil, place: place)
                }
            })
        }
    }

    public mutating func reduce(_ event: IslandEvent, now: Date) -> [IslandEffect] {
        var effects: [IslandEffect] = []
        let wasExpanded = isExpanded, wasEditing = isEditing
        let wasWatchingOutsideClicks = isExpanded && !isPinned
        let page = expansion.page
        let hadKeyboardFocus = takesKeyboardFocus
        let oldSwipe = pageSwipe, oldAgentSwipe = agentSwipe, oldAgent = openAgents?.focus

        switch event {
        case .pointerEntered:
            // AppKit re-sends "entered" when a tracking area is rebuilt under the pointer;
            // treating that as a new hover would reopen an island the user just closed.
            guard pointer != .inside else { return [] }
            pointerArrived(on: .inside, &effects)

        case .pointerEnteredBubble:
            guard pointer != .onBubble else { return [] }
            pointerArrived(on: .onBubble, &effects)

        case .pointerEnteredLeftBubble:
            guard pointer != .onLeftBubble else { return [] }
            pointerArrived(on: .onLeftBubble, &effects)

        case .pointerOnFoothold(let foothold):
            guard pageSwipe != .idle else { return [] }
            pointerArrived(on: .onFoothold(foothold), &effects)

        case .pointerExited, .pointerLeftBehind:
            guard pointer != .outside else { return [] }
            // The bubble goes into the island as it opens, and a narrow page may not reach the
            // pointer that opened it. Nor does the page reach a foothold. The pointer has not left
            // the page, so it gets time to come.
            let wasOnPage = pointer == .inside && event == .pointerExited
            pointer = .outside
            if closesWithoutPointer {
                schedule(.collapse, after: wasOnPage ? behavior.collapseDelay : behavior.peekDuration, &effects)
            }

        case .menuTracking(let open):
            // The host reports where the pointer is before it reports a menu closed, so `pointer`
            // is current here. A menu closed away from the island leaves it open: the pointer only
            // left to reach the menu, so that is not the user moving away.
            isMenuOpen = open
            isHeldAfterMenu = !open && isExpanded && pointer == .outside && !isDragging
            if open || isHeldAfterMenu { cancel(.collapse, &effects) }

        case .editing(let editing):
            editedPage = editing && !isDragging ? expansion.page : nil
            // The pointer may have left long ago; show the result for a moment.
            if wasEditing, !isEditing, pointer == .outside, closesWithoutPointer {
                schedule(.collapse, after: behavior.peekDuration, &effects)
            }
            if wasEditing, !isEditing, let agent = writtenToWhileAsked, viewedAgent == agent { viewedAgent = nil }
            writtenToWhileAsked = nil
            if isEditing {
                // Whoever the words are for stays in view until the user goes elsewhere, whatever the other agents ask.
                viewedAgent = viewedAgent ?? openAgents?.focus
                cancel(.collapse, &effects)
                // A click has it already; an accessibility client's press does not.
                effects.append(.claimKeyboardFocus)
            }

        case .pointerRested:
            // A HUD under the pointer is held instead (see `holdsTransients`); a click still opens.
            if pointer != .outside, pull == 0, restCanOpen, behavior.expandOnHover, !isExpanded, !isSuppressed, hud == nil {
                expand(origin: .hover, now: now, showing: pointedPage, &effects)
            }

        case .clicked:
            if case .expanded(let page, _) = expansion, isJustHoverOpened(now: now) {
                expansion = .expanded(page: page, origin: .click)
            } else if isExpanded {
                if !isPinned { collapse(now: now, &effects) }
            } else if !isSuppressed {
                expand(origin: .click, now: now, &effects)
            }

        case .clickedBubble:
            if !isExpanded, !isSuppressed { expand(origin: .click, now: now, showing: bubblePage, &effects) }

        case .clickedLeftBubble:
            if !isExpanded, !isSuppressed { expand(origin: .click, now: now, showing: leftBubblePage, &effects) }

        case .dismissPeek:
            dismissPeek(&effects)

        case .shelfSelection(let action):
            if let shelf = openShelf { shelfSelection.apply(action, to: shelf.items) }

        case .escape where !shelfSelection.paths.isEmpty:
            shelfSelection.apply(.clear, to: [])

        case .escape where wantedSize != nil && !keysMayBeForOthers:
            selectedControl = .size(nil)

        case .clickedOutside:
            if isExpanded, !isMenuOpen, !isPinned { collapse(now: now, &effects) }

        case .escape:
            if isExpanded, !isMenuOpen { collapse(now: now, &effects) }

        case .swipe(let direction):
            if takesSwipes { handleSwipe(direction, now: now, &effects) }
            pull = 0

        case .pull(let distance):
            pull = distance
            // The event that says they have lifted can be lost.
            if givesWay { schedule(.pull, after: PageSwipe.patience, &effects) }

        case .pageSwipe(let touch):
            if case .began = touch, !pagesCanSwipe { break }
            guard case .expanded(let front, let origin) = expansion else { break }
            pageSwipe.take(touch, front: front, pages: slidingPages, now: now)
            if let page = pageSwipe.page, page != front { view(page, origin: origin) }

        case .agentSwipe(let touch):
            guard let board = openAgents else { break }
            if case .began = touch, !agentsCanSwipe { break }
            agentSwipe.take(touch, front: board.focus, pages: board.sessions.map(\.key), now: now)
            if let agent = agentSwipe.page, agent != board.focus { view(agent, &effects) }
            // The ledger may put another in front at any time, such as when this one is done.
            if agentSwipe.isSliding { viewedAgent = agentSwipe.page }

        case .toggleDuo:
            guard !isDragging, !isSuppressed else { break }
            if case .expanded(let current, let origin) = expansion {
                if case .duo(let primary, _) = current {
                    view(activities.houses(primary) ? .activity(primary) : firstPage, origin: origin)
                    effects.append(.feedback(.pageTurn))
                } else if let pair = duoPair {
                    view(.duo(pair.primary.id, pair.secondary.id), origin: origin)
                    effects.append(.feedback(.pageTurn))
                }
            } else if let pair = duoPair {
                expand(origin: .shortcut, now: now, showing: .duo(pair.primary.id, pair.secondary.id), &effects)
            }

        case .showAgent(let agent, let drawn):
            guard let board = openAgents, board.focus != agent, board.sessions.contains(where: { $0.key == agent }) else { break }
            agentSwipe.turn(to: agent, from: board.focus, drawn: drawn, pages: board.sessions.map(\.key))
            view(agent, &effects)

        case .upsert(let activity, let alert):
            // Off means off, also for what its source had under way when the part was turned off.
            guard behavior.toolbox.shows(activity) else { return [] }
            // A hard ceiling no producer can push past; sources enforce tighter limits of their own.
            if activities[activity.id] == nil, activities.count >= Self.maximumActivities { return [] }
            let (stored, previous) = activities.upsert(activity)
            if case .agents(let old)? = previous?.content, case .agents(let new) = stored.content { keepViewedAgent(from: old, to: new) }
            let isLoose = activities.loose.contains(stored.id)
            if previous == nil, !isLoose { giveOpenPage(to: stored) }
            if let expiresAt = stored.expiresAt {
                schedule(.expiry(stored.id), after: max(0, expiresAt.timeIntervalSince(now)), &effects)
            } else if timers[.expiry(stored.id)] != nil {
                cancel(.expiry(stored.id), &effects)
            }
            // A background activity that starts quietly is not news: the shelf does at launch, and
            // when a file check finds its files again.
            if !isExpanded, !isLoose, alert || (previous == nil && stored.priority > .background) {
                newActivities.insert(stored.id)
            }
            if peek == stored.id, !stored.showsWhenClosed { clearPeek(&effects) }
            if let page = expansion.page, page.contains(stored.id) { see(stored.id, on: page) }
            if !stored.holdsPeek, heldPeeks.contains(stored.id) {
                // It was answered, here or elsewhere, so it no longer waits on the island.
                heldPeeks.removeAll { $0 == stored.id }
                if peek == stored.id { clearPeek(&effects) }
            }
            let isSeen = seenAsks[stored.id].map { $0.asks == stored.content.asks && $0.waiting >= stored.content.waiting } ?? false
            if alert, stored.holdsPeek, !isLoose, !isSeen, !heldPeeks.contains(stored.id) { heldPeeks.append(stored.id) }
            if alert, isLoose {
                effects.append(.alertPiece(stored.id, stored.priority == .urgent ? stored.content.hasOwnSound ? .voicedAlert : .alert : nil))
            } else if alert, !isSuppressed, !isDragging {
                if isExpanded, page?.contains(stored.id) != true {
                    includeInRing(stored, now: now)
                    headerID = stored.id
                    schedule(.header, after: behavior.peekDuration, &effects)
                } else if !isExpanded, !isSeen, !peekMakesWay(for: stored) {
                    if let peek, stored.priority > priority(of: peek) { deferredPeek = stored.id }
                } else if !isExpanded, !isSeen {
                    includeInRing(stored, now: now)
                    peek = stored.id
                    if !holdsTransients, hud == nil { schedule(.peek, after: behavior.peekDuration, &effects) }
                    if stored.priority == .urgent, (ring?.timers.count ?? 0) <= 1 {
                        effects.append(.feedback(stored.content.hasOwnSound ? .voicedAlert : .alert))
                    }
                }
            }

        case .end(let id):
            removeActivity(id, &effects)

        case .float(let id):
            // One that there is only one of can also be told to before it is live.
            guard activities[id]?.canFloat ?? Activity.standing.contains(id), !activities.loose.contains(id) else { break }
            activities.release(id)
            openPages?.removeAll { $0 == .activity(id) }
            newActivities.remove(id)
            heldPeeks.removeAll { $0 == id }
            if deferredPeek == id { deferredPeek = nil }
            if headerID == id { headerID = nil }
            if peek == id { clearPeek(&effects) }
            // The page went with it.
            if expansion.page?.contains(id) == true { collapse(now: now, &effects) }

        case .dock(let id):
            guard activities.loose.contains(id) else { break }
            activities.house(id)
            guard let activity = activities[id] else { break }
            giveOpenPage(to: activity)
            if !isExpanded { newActivities.insert(id) }
            // It waits for an answer, now below the notch again.
            if activity.holdsPeek, !heldPeeks.contains(id) { heldPeeks.append(id) }

        case .hud(let state):
            // Nobody would see it, and the haptic would come out of nowhere.
            guard showsHUD, behavior.toolbox.isOn(state.kind.part) else { break }
            hud = state
            if !holdsTransients { schedule(.hud, after: behavior.hudDuration, &effects) }
            if !state.isMuted, state.level <= 0 || state.level >= 1 {
                effects.append(.feedback(.levelEdge))
            }

        case .timerFired(let token):
            guard timers[token.slot] == token.serial else { return [] }
            timers[token.slot] = nil
            switch token.slot {
            case .collapse:
                // Held open after a menu: the exit that reached the menu is not a reason to close.
                if pointer == .outside, closesWithoutPointer { collapse(now: now, &effects) }
            case .hud:
                hud = nil
            case .header:
                headerID = nil
            case .peek:
                peek = nil
            case .pageSwipe:
                if let wait = pageSwipe.timeRanOut(now: now) { schedule(.pageSwipe, after: wait, &effects) }
            case .agentSwipe:
                if let wait = agentSwipe.timeRanOut(now: now) { schedule(.agentSwipe, after: wait, &effects) }
            case .pull:
                pull = 0
            case .expiry(let id):
                removeActivity(id, &effects)
            }

        case .suppress(let reason, let on):
            if on {
                suppressions.insert(reason)
                isDragging = false
                if reason == .asleep {
                    // What was under way is over, and no report says so. An island pinned open is there after the wake.
                    pointer = .outside
                    isMenuOpen = false
                    pageSwipe = .idle
                    agentSwipe = .idle
                }
                if isExpanded, !(reason == .asleep && isPinned) { collapse(now: now, &effects) }
                clearPeek(&effects)
            } else {
                suppressions.remove(reason)
            }

        case .command(let command):
            switch command {
            case .expand where !isExpanded && !isSuppressed: expand(origin: .command, now: now, &effects)
            case .collapse where isExpanded: collapse(now: now, &effects)
            case .toggle: isExpanded ? collapse(now: now, &effects) : (isSuppressed ? () : expand(origin: .command, now: now, &effects))
            case .pin: setPinned(true, now: now, &effects)
            case .unpin: setPinned(false, now: now, &effects)
            case .togglePin: setPinned(!isPinned, now: now, &effects)
            default: break
            }

        case .shortcut:
            if isExpanded {
                collapse(now: now, &effects)
            } else if !isSuppressed {
                expand(origin: .shortcut, now: now, &effects)
            }

        case .openLine:
            openLine(&effects)

        case .lineShortcut:
            // A pinned line can be in view while the keys are with another app. Then they come here.
            if expansion.page == .line, isEditing { collapse(now: now, &effects) } else { openLine(&effects) }
        case .pageShortcut(let page, let closes):
            guard !isSuppressed, !isDragging, pageExists(page) else { break }
            if !isExpanded {
                expand(origin: .shortcut, now: now, showing: page, &effects)
            } else if expansion.page == page, closes {
                collapse(now: now, &effects)
            } else {
                if expansion.page != page { effects.append(.feedback(.pageTurn)) }
                // The next keys are for this page now, also in an island that only a resting pointer had opened, or
                // whose keyboard went to another app since. A note that was typed on makes way, and is not waited for.
                if hadKeyboardFocus { effects.append(.claimKeyboardFocus) }
                editedPage = nil
                view(page, origin: .shortcut)
                cancel(.collapse, &effects)
            }

        case .accessibilityPress:
            if !isExpanded, !isSuppressed { expand(origin: .accessibility, now: now, &effects) }

        case .selectPage(let page):
            if !isDragging, case .expanded(let current, let origin) = expansion, pageExists(page) {
                view(page, origin: origin)
                if current != page { effects.append(.feedback(.pageTurn)) }
            }

        case .stepPage(let forward):
            guard !isDragging, case .expanded(let current, let origin) = expansion else { break }
            let all = pages
            let anchor: ExpandedPage = if case .duo(let primary, _) = current { .activity(primary) } else { current == .line ? .home : current }
            guard all.count > 1, let index = all.firstIndex(of: anchor) else { break }
            let target = all[(index + (forward ? 1 : -1) + all.count) % all.count]
            view(target, origin: origin)
            effects.append(.feedback(.pageTurn))

        case .selectAction(let forward):
            selectControl(forward: forward)

        case .stepSize(let larger):
            if case .size = selectedControl, keyedControls.contains(.size(nil)) {
                moveSize(larger: larger)
            } else {
                // The slider is away while the video is made, and its keys go to the buttons as everywhere else.
                selectControl(forward: larger)
            }

        case .moveSize(let larger):
            moveSize(larger: larger)

        case .pressSelectedAction:
            guard case .activity(let id)? = expansion.page else { break }
            if let action = keyedActions.first(where: { $0.id == selectedAction }) {
                effects.append(.performAction(id, action.id))
            } else if let size = wantedSize, keyedControls.contains(.size(nil)) {
                effects.append(.resizeFile(id, size))
                selectedControl = .size(nil)
            }

        case .pressAction(let index):
            let actions = keyedActions
            if case .activity(let id)? = expansion.page, actions.indices.contains(index) {
                effects.append(.performAction(id, actions[index].id))
            }

        case .togglePin:
            setPinned(!isPinned, now: now, &effects)

        case .setPinned(let pinned):
            setPinned(pinned, now: now, &effects)

        case .dragEntered:
            guard !isSuppressed, takesFiles else { break }
            isDragging = true
            editedPage = nil
            // A drag over the island brings the pointer back to it.
            isHeldAfterMenu = false
            cancel(.collapse, &effects)
            clearPeek(&effects)
            let origin: ExpansionOrigin
            if case .expanded(_, let current) = expansion { origin = current } else { origin = .drag }
            expansion = .expanded(page: .dropZone, origin: origin)

        case .dragExited, .dragEnded:
            guard isDragging else { break }
            isDragging = false
            if case .expanded(.dropZone, let origin) = expansion {
                expansion = .expanded(page: shelfPage, origin: origin)
                if pointer == .outside, closesWithoutPointer { schedule(.collapse, after: behavior.collapseDelay, &effects) }
            }

        case .dropped:
            isDragging = false
            isHeldAfterMenu = false
            effects.append(.feedback(.drop))
            if case .expanded(_, let origin) = expansion {
                view(shelfPage, origin: origin == .drag ? .drop : origin)
                // The pointer often reports nothing during a drag; close after a while unless it comes back.
                if pointer == .outside, closesWithoutPointer { schedule(.collapse, after: behavior.peekDuration, &effects) }
            }

        case .setBehavior(let newBehavior):
            let isRearranged = newBehavior.toolbox != behavior.toolbox, brought = hiddenOpenPages
            behavior = newBehavior
            if isRearranged {
                if let hud, !behavior.toolbox.isOn(hud.kind.part) {
                    self.hud = nil
                    cancel(.hud, &effects)
                }
                for activity in activities.ranked where !behavior.toolbox.shows(activity) { removeActivity(activity.id, &effects) }
                // The pages take their new places at once. Those of an open island otherwise keep theirs until it closes.
                openPages = isExpanded ? row(with: brought) : nil
            }
        }

        if wasExpanded != isExpanded { openPages = isExpanded ? pages : nil }
        keepOpenPageInRow()
        if !isExpanded { viewedAgent = nil }
        if let headerID, !isExpanded || isDragging || expansion.page?.contains(headerID) == true || activities[headerID] == nil {
            self.headerID = nil
            cancel(.header, &effects)
        }
        if isExpanded { deferredPeek = nil }
        if !isSuppressed, let next = deferredPeek.flatMap({ activities[$0] }), peekMakesWay(for: next) {
            peek = next.id
            deferredPeek = nil
        }
        if !isExpanded, !isSuppressed, let waiting = nextHeldPeek, let next = activities[waiting], peek == nil || (peekIsHeld && peekMakesWay(for: next)) {
            peek = waiting
        }
        if ring?.timers.last != (headerID ?? peek) { ring = nil }
        followSwipes(from: oldSwipe, oldAgentSwipe, now: now, &effects)
        // A push that closed the island is over, also when a peek comes after the page.
        if !givesWay || wasExpanded != isExpanded {
            pull = 0
            cancel(.pull, &effects)
        }
        if expansion.page == page, openAgents?.focus != oldAgent { selectedControl = nil }
        // The slider goes while the video is made again, and the size that was not taken with it.
        if wantedSize != nil, openWork?.slider == nil { selectedControl = .size(nil) }
        if expansion.page != page {
            selectedControl = nil
            shelfSelection = ShelfSelection()
            // Only a swipe leaves a foothold. The host now measures whether the pointer is on what is there instead.
            if case .onFoothold = pointer, pageSwipe == .idle { pointer = .inside }
        }
        if case .upsert(let activity, _) = event, expansion.page == .activity(activity.id) {
            if case .shelf(let shelf) = activity.content { shelfSelection.reconcile(shelf.items) }
            else { shelfSelection = ShelfSelection() }
        }
        holdOrReleaseTransients(&effects)
        if wasEditing, isExpanded, expansion.page != page { effects.append(.endEditing) }
        if takesKeyboardFocus, !hadKeyboardFocus { effects.append(.claimKeyboardFocus) }
        // VoiceOver was turned off. A name being typed keeps the keyboard until the island closes.
        if isExpanded, hadKeyboardFocus, !takesKeyboardFocus, !isEditing { effects.append(.releaseKeyboardFocus) }
        let isWatchingOutsideClicks = isExpanded && !isPinned
        if wasExpanded != isExpanded {
            if !isExpanded {
                effects.append(.releaseKeyboardFocus)
                effects.append(.feedback(.collapse))
            }
            if wasWatchingOutsideClicks != isWatchingOutsideClicks {
                effects.append(.watchOutsideClicks(isWatchingOutsideClicks))
            }
            if isExpanded { effects.append(.feedback(.expand)) }
        } else if wasWatchingOutsideClicks != isWatchingOutsideClicks {
            effects.append(.watchOutsideClicks(isWatchingOutsideClicks))
        }
        return effects
    }

    public var openShelf: ShelfContent? {
        guard case .activity(let id)? = expansion.page, case .shelf(let shelf)? = activities[id]?.content else { return nil }
        return shelf
    }

    public static let shelfID: ActivityID = "shelf"
    public static let clipboardID: ActivityID = "clipboard"
    public static let vitalsID: ActivityID = "vitals"

    /// Whether files can be dropped on the island.
    public var takesFiles: Bool { behavior.toolbox.isOn(.shelf) }

    /// Whether an activity's page is in the open island, in front or sliding in beside the one that is.
    public func showsPage(of id: ActivityID) -> Bool {
        guard case .expanded(let page, _, _) = presentation else { return false }
        return page == .activity(id) || pageSlide?.beside.contains { $0.page == .activity(id) } == true
    }

    /// After a drag, show the shelf if it has anything, otherwise whatever opening would show.
    private var shelfPage: ExpandedPage {
        if activities[Self.shelfID] != nil { return .activity(Self.shelfID) }
        return firstPage
    }

    /// What the island shows when nothing asks for another page: the first one of the user's order. Without an order it is
    /// the highest-ranked activity that also shows on the closed island, or Home.
    private var firstPage: ExpandedPage {
        let toolbox = behavior.toolbox
        let arranged = toolbox.pages(of: activities.housed)
        guard toolbox.order.isEmpty else { return arranged[0] }
        if let top = activities.housed.first(where: { $0.showsWhenClosed && !toolbox.hidesPage(of: $0) }) { return .activity(top.id) }
        return arranged.contains(.home) ? .home : arranged[0]
    }

    /// A hidden page that was opened from somewhere else gets a place at the end until the island closes, so that
    /// the header shows where the user is, and two fingers and the keys lead away from it.
    private mutating func keepOpenPageInRow() {
        let page: ExpandedPage
        switch expansion.page {
        case .activity(let id), .duo(let id, _): page = .activity(id)
        // The quick line is in Home's place.
        case .home, .line: page = .home
        case .dropZone, nil: return
        }
        if openPages?.contains(page) == false { openPages?.append(page) }
    }

    /// An activity that has just come to the island while it is open gets its page, unless the user hides that one.
    private mutating func giveOpenPage(to activity: Activity) {
        guard openPages != nil, !behavior.toolbox.hidesPage(of: activity) else { return }
        if behavior.toolbox.order.isEmpty { openPages?.append(.activity(activity.id)) } else { openPages = row(with: hiddenOpenPages) }
    }

    /// The hidden pages that have a place because they were opened from somewhere else.
    private var hiddenOpenPages: [ExpandedPage] { (openPages ?? []).filter(isHidden) }

    /// The pages in their places, and at the end those hidden ones that keep one until the island closes.
    private func row(with hidden: [ExpandedPage]) -> [ExpandedPage] {
        let row = behavior.toolbox.pages(of: activities.housed)
        return row + hidden.filter { !row.contains($0) && pageExists($0) }
    }

    /// The activity as the island shows it: on the open agents' page, with the agent the user went to in front.
    public func shown(_ id: ActivityID) -> Activity? {
        guard var activity = activities[id] else { return nil }
        if isExpanded, let viewedAgent, case .agents(let board) = activity.content, board.sessions.contains(where: { $0.key == viewedAgent }) {
            activity.content = .agents(board.showing(viewedAgent))
        }
        return activity
    }

    /// The activity as it is where `action` was pressed. The piece of agents that float has a pick of its own; an action
    /// names the session or the request it is for, so it is never another one's.
    public func shown(_ id: ActivityID, offering action: String) -> Activity? {
        guard var activity = shown(id) else { return nil }
        if activities.loose.contains(id), case .agents(let board) = activity.content {
            let boards = board.sessions.map { board.showing($0.key) }
            activity.content = .agents(boards.first { $0.actions.contains { $0.id == action } || $0.answerElsewhere?.id == action } ?? board)
        }
        return activity
    }

    /// The agents on the open page.
    private var openAgents: AgentBoard? {
        guard case .activity(let id)? = expansion.page, case .agents(let board)? = shown(id)?.content else { return nil }
        return board
    }

    /// The agents sliding through their page, or nil when the one in view is in its place.
    public var agentSlide: AgentSlide? { agentSwipe.view.map { AgentSlide(offset: $0.offset, beside: $0.beside) } }

    /// The action buttons of the open page.
    public var pageActions: [ActivityAction] {
        guard case .activity(let id)? = expansion.page else { return [] }
        return shown(id)?.actions ?? []
    }

    /// The transform on the open page.
    private var openWork: FileWork? {
        guard case .activity(let id)? = expansion.page, case .files(let work)? = shown(id)?.content else { return nil }
        return work
    }

    /// What the keys go to on the open page, one after the other: its buttons, and the slider after them.
    public var pageControls: [PageControl] {
        pageActions.map { .action($0.id) } + (openWork?.slider == nil ? [] : [.size(nil)])
    }

    private var keyedControls: [PageControl] { keysMayBeForOthers ? [] : pageControls }

    private mutating func selectControl(forward: Bool) {
        let controls = keyedControls
        guard !controls.isEmpty else { return }
        let here: PageControl? = wantedSize == nil ? selectedControl : .size(nil)
        let current = here.flatMap(controls.firstIndex(of:))
        let next = current.map { $0 + (forward ? 1 : -1) } ?? (forward ? 0 : -1)
        selectedControl = controls[(next + controls.count) % controls.count]
    }

    private mutating func moveSize(larger: Bool) {
        guard let (sizes, size) = openWork?.slider else { return }
        // A copy outside the slider's sizes has nothing further on that side, and keeps the size it has.
        let next = sizes.step(from: wantedSize ?? size, larger: larger)
        selectedControl = .size(next == size ? nil : next)
    }

    /// The action buttons that keys press. None while the island has the keyboard only because VoiceOver
    /// is on (`ExpansionOrigin.takesKeyboardFocus`): the next keys may be meant for the app in front.
    private var keyedActions: [ActivityAction] { keysMayBeForOthers ? [] : pageActions }

    private var keysMayBeForOthers: Bool {
        guard behavior.voiceOver, case .expanded(_, let origin) = expansion else { return false }
        return !origin.takesKeyboardFocus(voiceOver: false)
    }

    /// The agent that hears what is typed on the open island before anything there has the keys: the one in view.
    public var agentToTypeTo: AgentSession? {
        guard !isEditing, !keysMayBeForOthers, case .activity(let id)? = expansion.page, case .agents(let board)? = shown(id)?.content, board.front.reach != nil else { return nil }
        return board.front
    }

    // MARK: - Transitions

    /// Whether the island is open for a reason that takes the keyboard.
    private var takesKeyboardFocus: Bool {
        guard case .expanded(_, let origin) = expansion else { return false }
        return origin.takesKeyboardFocus(voiceOver: behavior.voiceOver)
    }

    /// Whether two fingers may take hold of the open page. Not while files are over the island or a
    /// menu is open: the page they belong to has to stay. What is being typed is kept, as by a page button.
    private var pagesCanSwipe: Bool {
        behavior.swipeBetweenPages && isExpanded && !isDragging && !isMenuOpen
    }

    /// Whether two fingers may go from agent to agent. With only one, a swipe up closes the island as on every page.
    public var agentsCanSwipe: Bool { pagesCanSwipe && (openAgents?.sessions.count ?? 0) > 1 }

    /// Puts another agent in view. The ledger hears of it too, and keeps it in front on the closed island unless one waits.
    private mutating func view(_ agent: AgentSessionKey, _ effects: inout [IslandEffect]) {
        viewedAgent = agent
        if case .activity(let id)? = expansion.page { effects.append(.performAction(id, AgentAction.focus(agent).id)) }
    }

    /// Another agent comes into view as `AgentBoard.stillViewed` says, but not while the user writes to the one in view.
    private mutating func keepViewedAgent(from old: AgentBoard, to new: AgentBoard) {
        guard let viewed = viewedAgent else { return }
        if let session = new.sessions.first(where: { $0.key == viewed }) {
            if session.request != nil || new.front.request == nil {
                writtenToWhileAsked = nil
            } else if isEditing {
                if new.front.request?.asks != old.front.request?.asks { writtenToWhileAsked = viewed }
                return
            }
        }
        viewedAgent = new.stillViewed(viewed, since: old)
    }

    /// Keeps the swipes in step with everything else that happened: pages slide only on the island and
    /// the page they started on, and agents only on theirs.
    private mutating func followSwipes(from oldPages: PageSwipe, _ oldAgents: AgentSwipe, now: Date, _ effects: inout [IslandEffect]) {
        let agents = openAgents
        if !pagesCanSwipe {
            if let front = expansion.page { pageSwipe.take(.cancelled, front: front, pages: slidingPages, now: now) }
            if let agents { agentSwipe.take(.cancelled, front: agents.focus, pages: agents.sessions.map(\.key), now: now) }
        }
        pageSwipe.keep(only: slidingPages, front: expansion.page)
        agentSwipe.keep(only: agents?.sessions.map(\.key) ?? [], front: agents?.focus)
        let landed = max(follow(pageSwipe, from: oldPages, .pageSwipe, &effects), follow(agentSwipe, from: oldAgents, .agentSwipe, &effects))
        if oldPages.isHeld || oldAgents.isHeld, pointer == .outside, closesWithoutPointer {
            // The pointer left while the fingers held the page. That counts from when it is in its place.
            schedule(.collapse, after: landed + behavior.collapseDelay, &effects)
        }
    }

    /// Whether two fingers going up or down mean the island. Not while they slide a page and only drift, nor while
    /// files are over the island or its menu is open: what these belong to has to stay.
    private var takesSwipes: Bool {
        behavior.swipeGestures && !pageSwipe.isSliding && !agentSwipe.isSliding && !isDragging && !isMenuOpen
    }

    /// Whether two fingers that go on this way will do something: open the island, close it, or put away what it shows.
    private var givesWay: Bool {
        guard pull != 0, takesSwipes else { return false }
        return pull > 0 ? !isExpanded && !isSuppressed : isExpanded || hud != nil || peek != nil
    }

    /// Gives a hold or a glide the timer that ends it. Returns how long it takes the page to land.
    private mutating func follow<Page>(_ swipe: Swipe<Page>, from old: Swipe<Page>, _ slot: TimerSlot, _ effects: inout [IslandEffect]) -> TimeInterval {
        switch swipe {
        case .idle:
            cancel(slot, &effects)
        case .held where !old.isHeld:
            schedule(slot, after: Swipe<Page>.patience, &effects)
            cancel(.collapse, &effects)
        case .settling(let settle) where swipe != old && (old.isHeld || old.page != settle.page):
            // It is drawn from its first frame on, a moment after this.
            let landed = settle.glide.duration + Swipe<Page>.landing
            schedule(slot, after: landed, &effects)
            return landed
        case .held, .settling:
            break
        }
        return 0
    }

    /// Whether the open island closes once the pointer has been away for long enough. A drop zone
    /// stays open until the drag itself ends, and the island until its menu closes and the pointer has
    /// come back since, until the user has finished typing, or until the fingers let go of the page.
    private var closesWithoutPointer: Bool {
        isExpanded && !isDragging && !isMenuOpen && !isHeldAfterMenu && !isEditing && !isPinned
            && !pageSwipe.isHeld && !agentSwipe.isHeld
    }

    /// A peek or HUD stays on screen while the pointer is on the closed island.
    private var holdsTransients: Bool { isBreathing }

    /// The peek on screen waits for the user, so no timer ends it.
    private var peekIsHeld: Bool { peek.map(heldPeeks.contains) ?? false }

    /// The most urgent of the peeks that wait, and the oldest of those.
    private var nextHeldPeek: ActivityID? { heldPeeks.max { priority(of: $0) < priority(of: $1) } }

    private func priority(of id: ActivityID) -> ActivityPriority { activities[id]?.priority ?? .background }

    /// A peek that waits for the user is replaced only by something more urgent, and never under the pointer.
    private func peekMakesWay(for activity: Activity) -> Bool {
        guard let peek, peekIsHeld else { return true }
        return !holdsTransients && activity.priority > priority(of: peek)
    }

    /// Keeps the peek and HUD dismiss timers in step with `holdsTransients`: cancelled while
    /// held, restarted in full once released. A peek is held behind a HUD as well.
    private mutating func holdOrReleaseTransients(_ effects: inout [IslandEffect]) {
        for (slot, present, duration) in [(TimerSlot.hud, hud != nil, behavior.hudDuration),
                                          (TimerSlot.peek, peek != nil, behavior.peekDuration)] where present {
            if holdsTransients || (slot == .peek && (peekIsHeld || hud != nil)) {
                cancel(slot, &effects)
            } else if timers[slot] == nil {
                schedule(slot, after: duration, &effects)
            }
        }
    }

    /// The page of the activity in the right bubble.
    private var bubblePage: ExpandedPage? { presentation.bubble.map { .activity($0.id) } }

    /// The page of the activity in the left bubble.
    private var leftBubblePage: ExpandedPage? { presentation.leftBubble.map { .activity($0.id) } }

    /// The page the pointer asks for by where it is: a bubble's page while on that bubble.
    private var pointedPage: ExpandedPage? {
        switch pointer {
        case .onBubble: bubblePage
        case .onLeftBubble: leftBubblePage
        default: nil
        }
    }

    /// Whether the island can go to a page, hidden or not.
    private func pageExists(_ page: ExpandedPage) -> Bool {
        switch page {
        case .home: true
        case .activity(let id): activities.houses(id)
        case .duo(let first, let second): activities.houses(first) && activities.houses(second)
        // No page button names these.
        case .dropZone, .line: false
        }
    }

    /// What the closed island opens on (docs/architecture.md, "Opening the island").
    private func openingPage(now: Date) -> ExpandedPage {
        if let peek, activities[peek] != nil { return .activity(peek) }
        let new = activities.housed.first { newActivities.contains($0.id) && !behavior.toolbox.hidesPage(of: $0) }
        let page = new.map { .activity($0.id) } ?? rememberedPage(now: now) ?? firstPage
        guard behavior.autoDuo, case .activity(let id) = page, activities[id]?.asksSomething == false,
              let pair = duoPair, pair.primary.id == id || pair.secondary.id == id else { return page }
        return .duo(pair.primary.id, pair.secondary.id)
    }

    private func rememberedPage(now: Date) -> ExpandedPage? {
        guard let lastPage else { return nil }
        // A negative interval means the clock went backwards; the memory can't be trusted.
        let age = now.timeIntervalSince(lastPage.closedAt)
        guard age >= 0, age < Self.pageMemoryDuration, pageExists(lastPage.page), !isHidden(lastPage.page) else { return nil }
        return lastPage.page
    }

    /// Whether the user took the page out of the header. It opens only when they ask for it.
    private func isHidden(_ page: ExpandedPage) -> Bool {
        switch page {
        case .home: behavior.toolbox.hidden.contains(.home)
        case .activity(let id): activities[id].map(behavior.toolbox.hidesPage) ?? false
        case .duo(let first, let second): isHidden(.activity(first)) || isHidden(.activity(second))
        case .dropZone, .line: false
        }
    }

    private func isJustHoverOpened(now: Date) -> Bool {
        guard let hoverOpenedAt else { return false }
        // A negative interval means the clock went backwards; the click then closes as usual.
        return (0..<Self.hoverConfirmDuration).contains(now.timeIntervalSince(hoverOpenedAt))
    }

    /// The pointer came onto a part of the island.
    private mutating func pointerArrived(on part: Pointer, _ effects: inout [IslandEffect]) {
        // The space between the island and its bubble is not part of either, so a pointer that
        // crosses it leaves first. One that did not leave had the other part grow or move under it.
        if pointer == .outside { restCanOpen = true }
        pointer = part
        // The pointer is back, so its next exit is a real one again.
        isHeldAfterMenu = false
        cancel(.collapse, &effects)
    }

    /// `asked` is the page the user pointed at, if they pointed at one.
    private mutating func expand(origin: ExpansionOrigin, now: Date, showing asked: ExpandedPage? = nil,
                                 _ effects: inout [IslandEffect]) {
        cancel(.collapse, &effects)
        let page = asked ?? openingPage(now: now)
        // Home for want of anything else is not a page the user went to, so it is not the one to come back to.
        let isLeftOver = page == .home && rememberedPage(now: now) == nil
        view(page, origin: origin)
        if isLeftOver { viewedPage = nil }
        clearPeek(&effects)
        isHeldAfterMenu = false
        if origin == .hover { hoverOpenedAt = now }
    }

    /// Shows a page in answer to the user, so it is the one to come back to and nothing is new any more.
    private mutating func view(_ page: ExpandedPage, origin: ExpansionOrigin) {
        if page != expansion.page { editedPage = nil }
        expansion = .expanded(page: page, origin: origin)
        // The line is no page to come back to. The one before it still is.
        if page != .line { viewedPage = page }
        newActivities = []
        switch page {
        case .activity(let id): see(id, on: page)
        case .duo(let first, let second): for id in [first, second] { see(id, on: page) }
        case .home, .dropZone, .line: break
        }
    }

    /// Opens the quick line ready to type, whatever the island shows.
    private mutating func openLine(_ effects: inout [IslandEffect]) {
        guard !isDragging, !isSuppressed, !isEditing || expansion.page != .line else { return }
        cancel(.collapse, &effects)
        let isTurning = isExpanded && expansion.page != .line
        if !isExpanded {
            clearPeek(&effects)
            isHeldAfterMenu = false
        }
        // The user asked for it, so it has the keyboard however the island was opened.
        view(.line, origin: .shortcut)
        editedPage = .line
        effects.append(.claimKeyboardFocus)
        if isTurning { effects.append(.feedback(.pageTurn)) }
    }

    /// The page shows the activity. Half a page does not show all that is asked, so that still has to be seen.
    private mutating func see(_ id: ActivityID, on page: ExpandedPage) {
        if case .duo = page, activities[id]?.asksSomething == true { return }
        see(id)
    }

    /// The user has seen what the activity asks, so its peek need not wait any longer.
    private mutating func see(_ id: ActivityID) {
        heldPeeks.removeAll { $0 == id }
        seenAsks[id] = activities[id].flatMap { shown in shown.content.asks.map { SeenAsk(asks: $0, waiting: shown.content.waiting) } }
    }

    private mutating func setPinned(_ pinned: Bool, now: Date, _ effects: inout [IslandEffect]) {
        if pinned {
            guard !isSuppressed else { return }
            if !isExpanded { expand(origin: .command, now: now, &effects) }
            guard !isPinned else { return }
            isPinned = true
            cancel(.collapse, &effects)
            effects.append(.feedback(.pin))
        } else {
            guard isPinned else { return }
            isPinned = false
            effects.append(.feedback(.pin))
            if pointer == .outside, closesWithoutPointer {
                schedule(.collapse, after: behavior.collapseDelay, &effects)
            }
        }
    }

    private mutating func collapse(now: Date, _ effects: inout [IslandEffect]) {
        cancel(.collapse, &effects)
        if let viewedPage { lastPage = PageMemory(page: viewedPage, closedAt: now) }
        viewedPage = nil
        if pointer != .outside { restCanOpen = false }
        isDragging = false
        isHeldAfterMenu = false
        isPinned = false
        hoverOpenedAt = nil
        editedPage = nil
        expansion = .collapsed
    }

    private mutating func handleSwipe(_ direction: SwipeDirection, now: Date, _ effects: inout [IslandEffect]) {
        switch direction {
        case .down:
            if !isExpanded, !isSuppressed { expand(origin: .swipe, now: now, showing: pointedPage, &effects) }
        case .up:
            // Dismiss whatever is on top, in presentation order.
            if isExpanded {
                collapse(now: now, &effects)
            } else if hud != nil {
                hud = nil
                cancel(.hud, &effects)
            } else {
                dismissPeek(&effects)
            }
        case .left, .right:
            guard !isExpanded, !isSuppressed else { break }
            let primary: Activity? = switch presentation {
            case .compact(let activity, _, _), .peek(let activity, _, _): activity
            default: nil
            }
            if case .nowPlaying? = primary?.content {
                effects.append(.feedback(.pageTurn))
                effects.append(.mediaSkip(next: direction == .left))
            }
        }
    }

    private mutating func removeActivity(_ id: ActivityID, _ effects: inout [IslandEffect]) {
        guard activities.remove(id) != nil else { return }
        if !Activity.standing.contains(id) { activities.house(id) }
        openPages?.removeAll { $0 == .activity(id) }
        newActivities.remove(id)
        heldPeeks.removeAll { $0 == id }
        seenAsks[id] = nil
        if timers[.expiry(id)] != nil { cancel(.expiry(id), &effects) }
        if peek == id { clearPeek(&effects) }
        if case .expanded(.activity(id), let origin) = expansion {
            expansion = .expanded(page: firstPage, origin: origin)
        } else if case .expanded(.duo(let first, let second), let origin) = expansion, first == id || second == id {
            let survivor = first == id ? second : first
            expansion = .expanded(page: activities.houses(survivor) ? .activity(survivor) : firstPage, origin: origin)
        }
    }

    /// The user sent the peek away. A pointer that was on it only for that does not open the island.
    private mutating func dismissPeek(_ effects: inout [IslandEffect]) {
        guard let peek else { return }
        see(peek)
        clearPeek(&effects)
        if pointer != .outside { restCanOpen = false }
    }

    /// Takes the peek off the island. One that waits for the user is back once there is room.
    private mutating func clearPeek(_ effects: inout [IslandEffect]) {
        guard peek != nil else { return }
        peek = nil
        cancel(.peek, &effects)
    }

    private mutating func schedule(_ slot: TimerSlot, after delay: TimeInterval, _ effects: inout [IslandEffect]) {
        let serial = nextSerial
        nextSerial += 1
        timers[slot] = serial
        effects.append(.schedule(TimerToken(slot: slot, serial: serial), after: delay))
    }

    private mutating func cancel(_ slot: TimerSlot, _ effects: inout [IslandEffect]) {
        guard timers.removeValue(forKey: slot) != nil else { return }
        effects.append(.cancel(slot))
    }
}
