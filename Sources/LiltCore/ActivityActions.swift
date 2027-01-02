import Foundation
import LiltletKit

extension GenericContent {
    /// The open island shows at most this many action pills; more would crowd out the title.
    public static let maximumShownActions = 3

    /// The pills of the open island, in the order the source gave them.
    public var shownActions: [ActivityAction] { Array(actions.prefix(Self.maximumShownActions)) }

    /// The one action small enough for beside the peek's text: the first.
    public var peekAction: ActivityAction? { actions.first }
}

extension Activity {
    /// The actions this activity offers. Only built-in ones carry any.
    public var actions: [ActivityAction] {
        guard !isExternal else { return [] }
        switch content {
        case .generic(let generic): return generic.shownActions
        case .agents(let board): return board.actions
        case .files(let work): return work.actions
        case .liltlet(let page): return page.actions
        default: return []
        }
    }

    /// The actions VoiceOver finds on the closed island, which reads only the activity's title. An agent's request
    /// is read on the pop-up or the page, and answered there.
    public var closedActions: [ActivityAction] {
        switch content {
        case .agents(let board) where board.front.request != nil: []
        // Its words stand on its page.
        case .liltlet: []
        default: actions
        }
    }

    /// Whether it asks something. Allow and every other answer is offered only where all of it is shown: on its page or its pop-up.
    public var asksSomething: Bool { holdsPeek || content.asks != nil }

    /// The buttons in half of the open island (`ExpandedPage.duo`), where words are cut.
    public var halfPageActions: [ActivityAction] { asksSomething ? [] : Array(actions.prefix(2)) }

    /// What its open page offers beside its buttons.
    var sideActions: [ActivityAction] {
        if case .agents(let board) = content { board.sideActions } else { [] }
    }

    /// The action the peek shows as a button beside its text, if any. A peek that stays has a row
    /// of buttons instead (`peekAnswers`).
    public var peekAction: ActivityAction? {
        guard !isExternal, !holdsPeek else { return nil }
        switch content {
        case .generic(let generic): return generic.peekAction
        case .agents: return closedActions.first
        // Stopping one that has only just begun is for its page.
        case .files(let work): return work.isWorking ? nil : work.actions.first
        default: return nil
        }
    }

    /// The actions a peek that stays shows in a row below its text: all of them, since showing
    /// only the first would leave out the other answers.
    public var peekAnswers: [ActivityAction] { holdsPeek ? actions : [] }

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
    /// The target of a press on `actionID` of an activity as it is now (`IslandModel.shown`), if it is still on the
    /// island and still offers that action. A press on a button that faded out a moment ago, or
    /// any press addressed to an external activity, goes nowhere.
    public static func resolve(_ activity: Activity?, action actionID: String) -> ActionTarget? {
        guard let activity,
              let action = (activity.actions + activity.sideActions).first(where: { $0.id == actionID }) else { return nil }
        return ActionTarget(source: activity.source, activity: activity.id, action: action)
    }
}

extension IslandLayout {
    /// The peek's action button, a fixed size so the window can hit-test it without asking SwiftUI.
    public static let peekActionSize = (width: 76.0, height: 24.0)
    /// Space between the peek's text or button and the peek's sides.
    public static let peekInset = 26.0
    /// Height of the peek's line of detail, below the wings.
    public static let peekDetailHeight = 44.0

    /// Space between two buttons of a peek that stays.
    public static let peekAnswerGap = 8.0
    /// A peek with a row of buttons is taller by this much: the row and the space below it.
    public static let peekAnswerRowHeight = 32.0

    /// The buttons of the peek of `activity`, in order, placed as `peekActionFrame` is.
    public func peekActionFrames(for activity: Activity) -> [(x: Double, y: Double, width: Double, height: Double)] {
        if let peek = agentPeek(activity) {
            // The button beside the words of a peek that only tells something.
            if !activity.holdsPeek { return activity.actions.first.map { [agentPeekJumpFrame(name: $0.title)] } ?? [] }
            return peek.frames(width: notch.width + 2 * AgentPeek.wing).map { ($0.x, notch.height + $0.y, $0.width, $0.height) }
        }
        let count = activity.peekAnswers.count
        guard count > 0 else { return activity.peekAction == nil ? [] : [peekActionFrame()] }
        let width = Self.peekAnswerWidth(count: count, notchWidth: notch.width), step = width + Self.peekAnswerGap
        let left = -(Double(count) * step - Self.peekAnswerGap) / 2
        return (0..<count).map { index in
            (left + Double(index) * step, notch.height + Self.peekDetailHeight, width, Self.peekActionSize.height)
        }
    }

    /// The width of each of `count` buttons in a peek that stays. One alone is as wide as one of
    /// two, so the island still opens from the rest of its row.
    public static func peekAnswerWidth(count: Int, notchWidth: Double) -> Double {
        let places = Double(max(count, 2))
        return (notchWidth + 2 * (peekWing - peekInset) - (places - 1) * peekAnswerGap) / places
    }

    /// The peek's action button, in points from the island's horizontal centre (x) and its top
    /// edge (y). Breathing widens the island evenly, so the button stays put relative to the centre.
    public func peekActionFrame() -> (x: Double, y: Double, width: Double, height: Double) {
        let size = Self.peekActionSize
        let half = notch.width / 2 + Self.peekWing
        return (half - Self.peekInset - size.width,
                notch.height + (Self.peekDetailHeight - size.height) / 2,
                size.width, size.height)
    }

    /// The button that leads to the agent, at the end of the title's line.
    func agentPeekJumpFrame(name: String) -> (x: Double, y: Double, width: Double, height: Double) {
        let width = AgentPeek.jumpWidth(name), height = Self.peekActionSize.height
        return (notch.width / 2 + AgentPeek.wing - AgentPeek.inset - width, notch.height + AgentPeek.titleTop + (AgentPeek.titleHeight - height) / 2, width, height)
    }

    /// The side of the square the peek's close button takes a press in. It fits in the inset left
    /// of the text, so it covers no words and moves none when it shows.
    public static let peekDismissSide = 20.0

    /// The peek's close button, placed as `peekActionFrame` is.
    public func peekDismissFrame(for activity: Activity) -> (x: Double, y: Double, width: Double, height: Double) {
        let side = Self.peekDismissSide
        if case .agents = activity.content {
            return (-(notch.width / 2 + AgentPeek.wing) + (AgentPeek.inset - side) / 2, notch.height + AgentPeek.titleTop + (AgentPeek.titleHeight - side) / 2, side, side)
        }
        return (-(notch.width / 2 + Self.peekWing) + (Self.peekInset - side) / 2,
                notch.height + (Self.peekDetailHeight - side) / 2,
                side, side)
    }
}
