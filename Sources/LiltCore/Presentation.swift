import Foundation

/// What the island shows, derived from `IslandModel`. Views and layout read only this.
public enum Presentation: Equatable, Sendable {
    case hidden
    case dormant
    /// Primary activity in the wings, optional secondary in the right bubble, optional tertiary in the left bubble.
    case compact(primary: Activity, secondary: Activity?, tertiary: Activity? = nil)
    case peek(Activity, secondary: Activity? = nil, tertiary: Activity? = nil)
    case hud(HUDState)
    case expanded(page: ExpandedPage, activity: Activity?, secondary: Activity? = nil)

    public var kind: Kind {
        switch self {
        case .hidden: .hidden
        case .dormant: .dormant
        case .compact: .compact
        case .peek: .peek
        case .hud: .hud
        case .expanded: .expanded
        }
    }

    public enum Kind: String, Sendable, Comparable {
        case hidden, dormant, compact, hud, peek, expanded

        /// Rough visual size order, used to pick an opening or closing spring.
        var rank: Int {
            switch self {
            case .hidden: 0
            case .dormant: 1
            case .compact: 2
            case .hud: 3
            case .peek: 4
            case .expanded: 5
            }
        }

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    /// The activity in the bubble beside the right wing, if there is one.
    public var bubble: Activity? {
        switch self {
        case .compact(_, let secondary, _), .peek(_, let secondary, _): secondary
        case .hidden, .dormant, .hud, .expanded: nil
        }
    }

    /// The third live activity in the bubble beside the left wing, if there is one.
    public var leftBubble: Activity? {
        switch self {
        case .compact(_, _, let tertiary), .peek(_, _, let tertiary): tertiary
        case .hidden, .dormant, .hud, .expanded: nil
        }
    }

    /// Whether going from `old` to `new` changes the page of an island that stays open, so one
    /// page body replaces another (`MotionSystem.pageSwap`). An activity updating on its own page,
    /// and opening or closing, are not page changes.
    public static func swapsPage(from old: Presentation?, to new: Presentation) -> Bool {
        guard case .expanded(let oldPage, _, _)? = old, case .expanded(let newPage, _, _) = new else { return false }
        return oldPage != newPage
    }

    /// The agent on the open agents' page.
    public var agentInView: AgentSessionKey? {
        if case .expanded(_, let activity?, _) = self, case .agents(let board) = activity.content { board.focus } else { nil }
    }

    /// Whether going from `previous` to this changes something SwiftUI has to animate: words,
    /// a symbol, a page, a HUD. A playhead update, or play and pause where no control draws it,
    /// does not. Animating that opens a spring on a shape that did not move, and the spring
    /// keeps ticking after the pixels have stopped.
    public func needsContentAnimation(from previous: Presentation) -> Bool {
        switch (previous, self) {
        case (.compact(let oldPrimary, let oldSecondary, let oldTertiary), .compact(let newPrimary, let newSecondary, let newTertiary)),
             (.peek(let oldPrimary, let oldSecondary, let oldTertiary), .peek(let newPrimary, let newSecondary, let newTertiary)):
            return !sameStillPicture(oldPrimary, newPrimary)
                || !sameStillOptional(oldSecondary, newSecondary)
                || !sameStillOptional(oldTertiary, newTertiary)
        case (.expanded(let oldPage, let oldActivity, let oldSecondary), .expanded(let newPage, let newActivity, let newSecondary)):
            if oldPage != newPage { return true }
            return !sameExpandedActivity(oldActivity, newActivity) || !sameExpandedActivity(oldSecondary, newSecondary)
        case (.hud(let old), .hud(let new)):
            return old != new
        default:
            return self != previous
        }
    }
}

/// Same drawn content, ignoring a Now Playing playhead. Compact wings and a peek do not draw
/// play or pause, so that flag is not part of this. The open page's button is compared separately.
private func sameStillPicture(_ old: Activity, _ new: Activity) -> Bool {
    guard old.id == new.id else { return false }
    switch (old.content, new.content) {
    case (.nowPlaying(let lhs), .nowPlaying(let rhs)):
        return lhs.title == rhs.title && lhs.artist == rhs.artist && lhs.album == rhs.album
            && lhs.duration == rhs.duration && lhs.artworkID == rhs.artworkID
    default:
        return old.content == new.content
    }
}

private func sameStillOptional(_ old: Activity?, _ new: Activity?) -> Bool {
    switch (old, new) {
    case (nil, nil): return true
    case (let old?, let new?): return sameStillPicture(old, new)
    default: return false
    }
}

/// The open page also draws the play/pause button, so a change of `isPlaying` there does animate.
private func sameExpandedActivity(_ old: Activity?, _ new: Activity?) -> Bool {
    switch (old, new) {
    case (nil, nil):
        return true
    case (let old?, let new?):
        guard sameStillPicture(old, new) else { return false }
        if case (.nowPlaying(let lhs), .nowPlaying(let rhs)) = (old.content, new.content) {
            return lhs.isPlaying == rhs.isPlaying
        }
        return true
    default:
        return false
    }
}

extension IslandModel {
    public var presentation: Presentation {
        if isSuppressed {
            if let hud, behavior.hudsInFullscreen, suppressions == [.fullscreen] { return .hud(hud) }
            return .hidden
        }
        if case .expanded(let page, _) = expansion {
            if case .duo(let first, let second) = page, let primary = shown(first), let secondary = shown(second) {
                return .expanded(page: page, activity: primary, secondary: secondary)
            }
            if case .activity(let id) = page, let activity = shown(id) {
                return .expanded(page: page, activity: activity)
            }
            if page == .dropZone {
                return .expanded(page: .dropZone, activity: activities[IslandModel.shelfID])
            }
            return .expanded(page: .home, activity: nil)
        }
        return closedPresentation
    }

    /// What the island shows while closed (ignoring current expansion), used to interpolate
    /// vertical pull-down and push-up transitions without visual jumps.
    public var closedPresentation: Presentation {
        if isSuppressed {
            if let hud, behavior.hudsInFullscreen, suppressions == [.fullscreen] { return .hud(hud) }
            return .hidden
        }
        if let hud { return .hud(hud) }
        if let peek, let activity = alertActivity(peek) {
            let secondary = activities.next(to: peek)
            let tertiary = behavior.dualBubbles ? secondary.flatMap { activities.third(besides: peek, and: $0.id) } : nil
            return .peek(activity, secondary: secondary, tertiary: tertiary)
        }
        if let primary = activities.primary {
            let secondary = activities.next(to: primary.id)
            let tertiary = behavior.dualBubbles ? secondary.flatMap { activities.third(besides: primary.id, and: $0.id) } : nil
            return .compact(primary: primary, secondary: secondary, tertiary: tertiary)
        }
        return .dormant
    }

    /// Whether a HUD sent now would be on screen: whenever the island is not hidden. The closed
    /// island shows it as its presentation and the open one in its header, so opening or closing
    /// never moves keys between Lilt and macOS. Hidden means suppressed, except for HUDs kept
    /// in fullscreen apps. Keys Lilt cannot answer visibly go to the system.
    public var showsHUD: Bool {
        if isSuppressed { return behavior.hudsInFullscreen && suppressions == [.fullscreen] }
        return true
    }

    /// Where on the closed island the pointer is. That part acknowledges it by growing a little.
    public var hover: Pointer { isExpanded || isSuppressed ? .outside : pointer }

    /// The pointer is on the closed island or its bubble.
    public var isBreathing: Bool { hover != .outside }
}
