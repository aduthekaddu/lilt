import Foundation

/// The measures of what drops below the wings when an agent has something to say. The view draws with
/// them, and the window finds the buttons with them, so both always agree.
public struct AgentPeek: Equatable, Sendable {
    public static let wing = 150.0
    public static let inset = 22.0
    /// The line that names the project and says what it is about.
    public static let titleHeight = 20.0
    public static let titleTop = 6.0
    static let bottom = 14.0
    public static let gap = 8.0
    /// A line of code, and a line of words.
    public static let lineHeight = 15.0, wordHeight = 16.0
    public static let cardPadding = 8.0
    public static let warningHeight = 17.0
    public static let buttonHeight = 28.0
    public static let optionHeight = 34.0, optionGap = 6.0

    /// The button that leads to the agent's window is as wide as the window's name needs.
    public static func jumpWidth(_ name: String) -> Double { min(38 + 7.2 * Double(name.count), 120) }

    /// How lines of text are counted before they are laid out: how wide a letter of code and one of words is.
    static let codeLetter = 6.95, wordLetter = 6.4

    /// Lines of the card with the command, the change or the agent's words. 0 without a card.
    public let lines: Int
    /// The card holds words, not code.
    let isWords: Bool
    public let hasWarning: Bool
    /// One option per row, or one row of buttons.
    public let options: Int
    public let buttons: Int
    /// Rows of a question's own words.
    public let questionLines: Int

    public init(_ board: AgentBoard, width: Double) {
        let session = board.front
        func rows(_ text: String, letter: Double = Self.wordLetter, padding: Double = Self.cardPadding + 1, most: Int) -> Int {
            let letters = Int((width - 2 * Self.inset - 2 * padding) / letter)
            return min(most, text.split(separator: "\n", omittingEmptySubsequences: true).reduce(0) { $0 + max(1, ($1.count + letters - 1) / letters) })
        }
        func rows(_ stage: AgentStage, most: Int) -> Int {
            switch stage {
            case .diff(let diff): min(most, diff.lines.count)
            case .command(let command): rows("$ " + command.text, letter: Self.codeLetter, most: most)
            case .message(let words), .failure(let words), .prompt(let words): rows(words, most: most)
            case .tool(_, _, let subject): subject.isEmpty ? 0 : 1
            case .idle: 0
            }
        }
        switch session.request?.subject {
        case .permission(let call, let warning):
            (lines, hasWarning, options, questionLines) = (rows(call.stage, most: 5), warning != nil, 0, 0)
            buttons = board.actions.count
        case .plan(let plan):
            (lines, hasWarning, options, questionLines) = (rows(plan, most: 5), false, 0, 0)
            buttons = board.actions.count
        case .questions:
            (lines, hasWarning) = (0, false)
            options = session.request?.question?.options.count ?? 0
            buttons = session.request?.question?.allowsSeveral == true ? 1 : 0
            questionLines = rows(session.request?.question?.text ?? "", padding: 0, most: 2)
        case nil:
            (lines, hasWarning, options, buttons, questionLines) = (rows(session.stage, most: 2), false, 0, 0, 0)
        }
        isWords = switch (session.request?.subject, session.stage) {
        case (.plan, _), (nil, .message), (nil, .failure), (nil, .prompt): true
        default: false
        }
    }

    public var cardHeight: Double { lines == 0 ? 0 : Double(lines) * (isWords ? Self.wordHeight : Self.lineHeight) + 2 * Self.cardPadding }
    public var questionHeight: Double { Double(questionLines) * 17 }

    /// From the bottom of the wings to the first button.
    var words: Double {
        Self.titleTop + Self.titleHeight + (lines == 0 ? 0 : Self.gap + cardHeight) + (hasWarning ? Self.gap - 2 + Self.warningHeight : 0) + (questionLines == 0 ? 0 : 4 + questionHeight)
    }

    var optionsHeight: Double { options == 0 ? 0 : Self.gap + Double(options) * (Self.optionHeight + Self.optionGap) - Self.optionGap }
    public var height: Double { words + optionsHeight + (buttons == 0 ? 0 : Self.gap + Self.buttonHeight) + Self.bottom }

    /// The frames of the buttons below the words, in the order of the board's actions, from the middle and the top of the peek.
    func frames(width: Double) -> [(x: Double, y: Double, width: Double, height: Double)] {
        let room = width - 2 * Self.inset
        let rows = (0..<options).map { index in
            (-room / 2, words + Self.gap + Double(index) * (Self.optionHeight + Self.optionGap), room, Self.optionHeight)
        }
        let each = (room - Double(max(buttons, 1) - 1) * Self.gap) / Double(max(buttons, 1))
        return rows + (0..<buttons).map { index in
            (-room / 2 + Double(index) * (each + Self.gap), words + optionsHeight + Self.gap, each, Self.buttonHeight)
        }
    }
}

extension IslandLayout {
    static func peekWing(for activity: Activity) -> Double { if case .agents = activity.content { AgentPeek.wing } else { peekWing } }

    /// The measures of the agents' peek, or nil for any other activity.
    public func agentPeek(_ activity: Activity) -> AgentPeek? {
        guard case .agents(let board) = activity.content else { return nil }
        return AgentPeek(board, width: notch.width + 2 * AgentPeek.wing)
    }
}
