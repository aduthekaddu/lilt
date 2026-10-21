import Foundation

/// Timing and interaction preferences the reducer needs. Defaults are tuned by hand
/// against captures of the shipping apps (see docs/research).
public struct IslandBehavior: Equatable, Sendable {
    public var expandOnHover: Bool
    public var hoverDelay: TimeInterval
    public var collapseDelay: TimeInterval
    public var hudDuration: TimeInterval
    public var peekDuration: TimeInterval
    public var haptics: Bool
    /// Keep showing HUDs while a fullscreen app suppresses the island.
    public var hudsInFullscreen: Bool

    public init(expandOnHover: Bool = true, hoverDelay: TimeInterval = 0.22, collapseDelay: TimeInterval = 0.3,
                hudDuration: TimeInterval = 1.5, peekDuration: TimeInterval = 2.8, haptics: Bool = true,
                hudsInFullscreen: Bool = true) {
        self.expandOnHover = expandOnHover
        self.hoverDelay = hoverDelay
        self.collapseDelay = collapseDelay
        self.hudDuration = hudDuration
        self.peekDuration = peekDuration
        self.haptics = haptics
        self.hudsInFullscreen = hudsInFullscreen
    }
}

public enum Suppression: String, Sendable, CaseIterable, Codable {
    case fullscreen, userHidden, noDisplay
}

public enum Pointer: String, Equatable, Sendable {
    case outside, inside
}

public enum ExpandedPage: Hashable, Sendable {
    case home
    case activity(ActivityID)
    /// Shown while files are dragged over the island.
    case dropZone
}

public enum ExpansionOrigin: String, Sendable {
    case hover, click, swipe, command, drag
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
}

public struct HUDState: Equatable, Sendable {
    public var kind: HUDKind
    public var level: Double
    public var isMuted: Bool
    /// Output device or display name, shown when it is not the default.
    public var target: String?

    public init(kind: HUDKind, level: Double, isMuted: Bool = false, target: String? = nil) {
        self.kind = kind
        self.level = min(1, max(0, level))
        self.isMuted = isMuted
        self.target = target
    }
}

public enum TimerSlot: Hashable, Sendable {
    case hoverIntent
    case collapse
    case hud
    case peek
    case expiry(ActivityID)
}

/// A scheduled timer. Only the newest token per slot is live; older ones are ignored when they fire.
public struct TimerToken: Hashable, Sendable {
    public let slot: TimerSlot
    public let serial: UInt64
}

public enum SwipeDirection: String, Sendable {
    case up, down, left, right
}

public enum IslandCommand: String, Sendable, Codable {
    case expand, collapse, toggle
}

public enum HapticKind: String, Sendable {
    case expand, alert, levelEdge
}

public enum IslandEvent: Equatable, Sendable {
    case pointerEntered
    case pointerExited
    /// A primary click on the island's own surface (not on a control inside it).
    case clicked
    case clickedOutside
    case swipe(SwipeDirection)
    case escape
    case upsert(Activity, alert: Bool)
    case end(ActivityID)
    case hud(HUDState)
    case timerFired(TimerToken)
    case suppress(Suppression, Bool)
    case command(IslandCommand)
    case selectPage(ExpandedPage)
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

public enum IslandEffect: Equatable, Sendable {
    case schedule(TimerToken, after: TimeInterval)
    case cancel(TimerSlot)
    case haptic(HapticKind)
    /// Watch for clicks outside the island; only needed while it is expanded.
    case watchOutsideClicks(Bool)
}

/// The whole island state. `reduce` is the only way it changes, and `presentation`
/// is derived from it, never stored.
public struct IslandModel: Equatable, Sendable {
    public private(set) var activities = ActivityStore()
    public private(set) var hud: HUDState?
    public private(set) var peek: ActivityID?
    public private(set) var pointer: Pointer = .outside
    public private(set) var expansion: Expansion = .collapsed
    public private(set) var suppressions: Set<Suppression> = []
    public private(set) var behavior: IslandBehavior
    public private(set) var timers: [TimerSlot: UInt64] = [:]
    public private(set) var isDragging = false
    private var nextSerial: UInt64 = 1

    public static let maximumActivities = 64

    public init(behavior: IslandBehavior = IslandBehavior()) {
        self.behavior = behavior
    }

    public var isExpanded: Bool {
        if case .expanded = expansion { return true }
        return false
    }

    public var isSuppressed: Bool { !suppressions.isEmpty }

    /// Pages the expanded island can show, in display order.
    public var pages: [ExpandedPage] {
        activities.ranked.map { ExpandedPage.activity($0.id) } + [.home]
    }

    public mutating func reduce(_ event: IslandEvent, now: Date) -> [IslandEffect] {
        var effects: [IslandEffect] = []
        let wasExpanded = isExpanded

        switch event {
        case .pointerEntered:
            // AppKit re-sends "entered" when a tracking area is rebuilt under the pointer;
            // treating that as a new hover would reopen an island the user just closed.
            guard pointer != .inside else { return [] }
            pointer = .inside
            cancel(.collapse, &effects)
            if !isExpanded, behavior.expandOnHover, !isSuppressed {
                schedule(.hoverIntent, after: behavior.hoverDelay, &effects)
            }

        case .pointerExited:
            guard pointer != .outside else { return [] }
            pointer = .outside
            cancel(.hoverIntent, &effects)
            // A drop zone stays open until the drag itself ends.
            if isExpanded, !isDragging {
                schedule(.collapse, after: behavior.collapseDelay, &effects)
            }

        case .clicked:
            cancel(.hoverIntent, &effects)
            if isExpanded {
                collapse(&effects)
            } else if !isSuppressed {
                expand(origin: .click, &effects)
            }

        case .clickedOutside, .escape:
            if isExpanded { collapse(&effects) }

        case .swipe(let direction):
            handleSwipe(direction, &effects)

        case .upsert(let activity, let alert):
            // A hard ceiling no producer can push past; sources enforce tighter limits of their own.
            if activities[activity.id] == nil, activities.count >= Self.maximumActivities { return [] }
            let stored = activities.upsert(activity).stored
            if let expiresAt = stored.expiresAt {
                schedule(.expiry(stored.id), after: max(0, expiresAt.timeIntervalSince(now)), &effects)
            } else if timers[.expiry(stored.id)] != nil {
                cancel(.expiry(stored.id), &effects)
            }
            if alert, !isExpanded, !isSuppressed {
                peek = stored.id
                schedule(.peek, after: behavior.peekDuration, &effects)
                if stored.priority == .urgent, behavior.haptics { effects.append(.haptic(.alert)) }
            }

        case .end(let id):
            removeActivity(id, &effects)

        case .hud(let state):
            hud = state
            schedule(.hud, after: behavior.hudDuration, &effects)
            if behavior.haptics, !state.isMuted, state.level <= 0 || state.level >= 1 {
                effects.append(.haptic(.levelEdge))
            }

        case .timerFired(let token):
            guard timers[token.slot] == token.serial else { return [] }
            timers[token.slot] = nil
            switch token.slot {
            case .hoverIntent:
                if pointer == .inside, !isExpanded, !isSuppressed { expand(origin: .hover, &effects) }
            case .collapse:
                if pointer == .outside, isExpanded, !isDragging { collapse(&effects) }
            case .hud:
                hud = nil
            case .peek:
                peek = nil
            case .expiry(let id):
                removeActivity(id, &effects)
            }

        case .suppress(let reason, let on):
            if on {
                suppressions.insert(reason)
                isDragging = false
                if isExpanded { collapse(&effects) }
                cancel(.hoverIntent, &effects)
                clearPeek(&effects)
            } else {
                suppressions.remove(reason)
            }

        case .command(let command):
            switch command {
            case .expand where !isExpanded && !isSuppressed: expand(origin: .command, &effects)
            case .collapse where isExpanded: collapse(&effects)
            case .toggle: isExpanded ? collapse(&effects) : (isSuppressed ? () : expand(origin: .command, &effects))
            default: break
            }

        case .selectPage(let page):
            if !isDragging, case .expanded(_, let origin) = expansion, pages.contains(page) {
                expansion = .expanded(page: page, origin: origin)
            }

        case .dragEntered:
            guard !isSuppressed else { break }
            isDragging = true
            cancel(.hoverIntent, &effects)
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
                if pointer == .outside { schedule(.collapse, after: behavior.collapseDelay, &effects) }
            }

        case .dropped:
            isDragging = false
            if case .expanded(_, let origin) = expansion {
                expansion = .expanded(page: shelfPage, origin: origin)
                // The pointer often reports nothing during a drag; close after a while unless it comes back.
                if pointer == .outside { schedule(.collapse, after: behavior.peekDuration, &effects) }
            }

        case .setBehavior(let newBehavior):
            behavior = newBehavior
            if !behavior.expandOnHover { cancel(.hoverIntent, &effects) }
        }

        if wasExpanded != isExpanded {
            effects.append(.watchOutsideClicks(isExpanded))
            if isExpanded, behavior.haptics { effects.append(.haptic(.expand)) }
        }
        return effects
    }

    public static let shelfID: ActivityID = "shelf"

    /// After a drag, show the shelf if it has anything, otherwise whatever opening would show.
    private var shelfPage: ExpandedPage {
        if activities[Self.shelfID] != nil { return .activity(Self.shelfID) }
        return activities.primary.map { .activity($0.id) } ?? .home
    }

    // MARK: - Transitions

    private mutating func expand(origin: ExpansionOrigin, _ effects: inout [IslandEffect]) {
        cancel(.hoverIntent, &effects)
        cancel(.collapse, &effects)
        let page: ExpandedPage
        if let peek, activities[peek] != nil {
            page = .activity(peek)
        } else if let primary = activities.primary {
            page = .activity(primary.id)
        } else {
            page = .home
        }
        clearPeek(&effects)
        expansion = .expanded(page: page, origin: origin)
    }

    private mutating func collapse(_ effects: inout [IslandEffect]) {
        cancel(.hoverIntent, &effects)
        cancel(.collapse, &effects)
        isDragging = false
        expansion = .collapsed
    }

    private mutating func handleSwipe(_ direction: SwipeDirection, _ effects: inout [IslandEffect]) {
        switch direction {
        case .down:
            if !isExpanded, !isSuppressed { expand(origin: .swipe, &effects) }
        case .up:
            // Dismiss whatever is on top, in presentation order.
            if isExpanded {
                collapse(&effects)
            } else if hud != nil {
                hud = nil
                cancel(.hud, &effects)
            } else if peek != nil {
                clearPeek(&effects)
            }
        case .left, .right:
            guard case .expanded(let current, let origin) = expansion else { return }
            let all = pages
            guard let index = all.firstIndex(of: current), all.count > 1 else { return }
            let step = direction == .left ? 1 : -1
            let next = all[(index + step + all.count) % all.count]
            expansion = .expanded(page: next, origin: origin)
        }
    }

    private mutating func removeActivity(_ id: ActivityID, _ effects: inout [IslandEffect]) {
        guard activities.remove(id) != nil else { return }
        if timers[.expiry(id)] != nil { cancel(.expiry(id), &effects) }
        if peek == id { clearPeek(&effects) }
        if case .expanded(.activity(id), let origin) = expansion {
            let fallback = activities.primary.map { ExpandedPage.activity($0.id) } ?? .home
            expansion = .expanded(page: fallback, origin: origin)
        }
    }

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
