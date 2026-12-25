import Foundation

extension GenericContent {
    /// The open island shows at most this many action pills; more would crowd out the title.
    public static let maximumShownActions = 3

    /// The pills of the open island, in the order the source gave them.
    public var shownActions: [ActivityAction] { Array(actions.prefix(Self.maximumShownActions)) }

    /// The one action small enough for the peek: the first.
    public var peekAction: ActivityAction? { actions.first }
}

extension Activity {
    /// The actions this activity offers. Only generic activities from built-in sources have any.
    public var actions: [ActivityAction] {
        guard case .generic(let generic) = content, !isExternal else { return [] }
        return generic.shownActions
    }

    /// The action the peek shows as a button, if any.
    public var peekAction: ActivityAction? {
        guard case .generic(let generic) = content, !isExternal else { return nil }
        return generic.peekAction
    }

    /// Published by another process through the `lilt` command or a notification.
    public var isExternal: Bool { id.rawValue.hasPrefix("ext:") || source.hasPrefix("external:") }
}

/// A press the island will hand to a source: which source, and the action as the activity
/// offered it.
public struct ActionTarget: Equatable, Sendable {
    public let source: String
    public let activity: ActivityID
    public let action: ActivityAction
}

public enum ActivityActionRouting {
    /// The target of a press on `actionID` of `activityID`, if that activity is still on the
    /// island and still offers that action. A press on a button that faded out a moment ago, or
    /// any press addressed to an external activity, goes nowhere.
    public static func resolve(activity activityID: ActivityID, action actionID: String,
                               in activities: ActivityStore) -> ActionTarget? {
        guard let activity = activities[activityID],
              let action = activity.actions.first(where: { $0.id == actionID }) else { return nil }
        return ActionTarget(source: activity.source, activity: activityID, action: action)
    }
}

extension IslandLayout {
    /// The open generic page grows by this much when its activity has actions, for the row of pills.
    public static let actionRowHeight = 34.0
    /// The peek's action button, a fixed size so the window can hit-test it without asking SwiftUI.
    public static let peekActionSize = (width: 76.0, height: 24.0)
    /// Space between the peek's text or button and the peek's sides.
    public static let peekInset = 26.0
    /// Height of the peek's line of detail, below the wings.
    public static let peekDetailHeight = 44.0

    /// The peek's action button, in points from the island's horizontal centre (x) and its top
    /// edge (y). Breathing widens the island evenly, so the button stays put relative to the centre.
    public func peekActionFrame() -> (x: Double, y: Double, width: Double, height: Double) {
        let size = Self.peekActionSize
        let half = notch.width / 2 + Self.peekWing
        return (half - Self.peekInset - size.width,
                notch.height + (Self.peekDetailHeight - size.height) / 2,
                size.width, size.height)
    }

    /// The side of the square the peek's close button takes a press in. It fits in the inset left
    /// of the text, so it covers no words and moves none when it shows.
    public static let peekDismissSide = 20.0

    /// The peek's close button, placed as `peekActionFrame` is.
    public func peekDismissFrame() -> (x: Double, y: Double, width: Double, height: Double) {
        let side = Self.peekDismissSide
        return (-(notch.width / 2 + Self.peekWing) + (Self.peekInset - side) / 2,
                notch.height + (Self.peekDetailHeight - side) / 2,
                side, side)
    }
}
