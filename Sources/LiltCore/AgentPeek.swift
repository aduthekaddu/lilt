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

    /// A question with the most words and the most answers, and a button to send them.
    static let tallest = titleTop + titleHeight + 4 + Double(mostQuestionRows) * questionRow + 2 * gap
        + Double(AgentHookProtocol.maximumOptions) * (optionHeight + optionGap) - optionGap + buttonHeight + bottom
    static let questionRow = 17.0

    /// How lines of text are counted before they are laid out: how wide a letter of code and one of words is.
    /// Requests count with the widest letters (`rowsNeeded`), because a row too few would hide something.
    static let codeLetter = 7.15, wordLetter = 6.4
    /// The most rows of a request that gets its buttons here.
    static let mostRows = 8
    /// A question has all its words on the island, or the agent asks it in its own window. Counted with letters of
    /// ordinary width; words that are wider than that are drawn down to `smallestQuestion` of their size.
    public static let mostQuestionRows = 4, smallestQuestion = 0.8
    static let questionLetters = 70
    static let optionLetters = 29
    public static let smallestOption = 0.75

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
    /// The request is longer than the card. Allow stands only beside all that it allows, so the page asks.
    public let continuesOnPage: Bool

    public init(_ board: AgentBoard, width: Double) {
        let session = board.front, room = width - 2 * Self.inset - 2 * (Self.cardPadding + 1)
        let needed = session.request.flatMap { Self.rowsNeeded(by: $0.subject, width: room, most: Self.mostRows) } ?? 0
        continuesOnPage = needed > Self.mostRows
        // Enough to see what it is about.
        let shown = continuesOnPage ? 5 : needed
        func rows(_ text: String, letter: Double = Self.wordLetter, padding: Double = Self.cardPadding + 1, most: Int) -> Int {
            let letters = Int((width - 2 * Self.inset - 2 * padding) / letter)
            return min(most, text.split(separator: "\n", omittingEmptySubsequences: true).reduce(0) { $0 + max(1, ($1.count + letters - 1) / letters) })
        }
        func rows(_ stage: AgentStage, most: Int) -> Int {
            switch stage {
            case .diff(let diff): min(most, max(1, diff.lines.count))
            case .command(let command): rows("$ " + command.text, letter: Self.codeLetter, most: most)
            case .message(let words), .failure(let words), .prompt(let words): rows(words, most: most)
            case .tool(_, _, let subject): subject.isEmpty ? 0 : 1
            case .idle: 0
            }
        }
        switch session.request?.subject {
        case .permission(_, let warning):
            (lines, hasWarning, options, questionLines) = (shown, warning != nil, 0, 0)
            buttons = continuesOnPage ? 0 : board.actions.count
        case .plan:
            (lines, hasWarning, options, questionLines) = (shown, false, 0, 0)
            buttons = continuesOnPage ? 0 : board.actions.count
        case .questions:
            (lines, hasWarning) = (0, false)
            options = session.request?.question?.options.count ?? 0
            buttons = session.request?.question?.allowsSeveral == true ? 1 : 0
            questionLines = min(Self.mostQuestionRows, session.request?.question?.rows ?? 0)
        case nil:
            (lines, hasWarning, options, buttons, questionLines) = (rows(session.stage, most: 2), false, 0, 0, 0)
        }
        isWords = switch (session.request?.subject, session.stage) {
        case (.plan, _), (nil, .message), (nil, .failure), (nil, .prompt): true
        default: false
        }
    }

    public var cardHeight: Double { lines == 0 ? 0 : Double(lines) * (isWords ? Self.wordHeight : Self.lineHeight) + 2 * Self.cardPadding }
    public var questionHeight: Double { Double(questionLines) * Self.questionRow }

    /// From the bottom of the wings to the first button.
    var words: Double {
        Self.titleTop + Self.titleHeight + (lines == 0 ? 0 : Self.gap + cardHeight) + (hasWarning ? Self.gap - 2 + Self.warningHeight : 0) + (questionLines == 0 ? 0 : 4 + questionHeight)
    }

    var optionsHeight: Double { options == 0 ? 0 : Self.gap + Double(options) * (Self.optionHeight + Self.optionGap) - Self.optionGap }
    public var height: Double { words + optionsHeight + (buttons == 0 && !continuesOnPage ? 0 : Self.gap + Self.buttonHeight) + Self.bottom }

    /// The rows that all of a request takes in a card with this much room for text, or nil for a question.
    /// Never too few. It stops counting above `most`.
    public static func rowsNeeded(by subject: AgentRequest.Subject, width: Double, most: Int) -> Int? {
        let letters = Int(width / codeLetter)
        var total = 0
        func add(_ text: String, _ letters: Int, isCode: Bool = true) {
            guard total <= most else { return }
            total += rows(text, letters: letters, isCode: isCode, most: most - total)
        }
        switch subject {
        case .questions: return nil
        case .plan(let plan): add(plan, Int(width / 7.4), isCode: false)
        case .permission(let call, _):
            switch call.stage {
            // The text stands beside a mark or a line number.
            case .command(let command): add(command.text, letters - 2)
            case .diff(let diff):
                if diff.showsPath { add(diff.path, letters) }
                for line in diff.lines where total <= most { add(line.text, letters - 5) }
            default: add(call.name, letters - 4)
            }
            for line in call.details where total <= most { add(line, letters) }
        }
        return total
    }

    /// Writing whose letters are at most as wide as an emoji. Others can be as wide as a word, so each counts as a row.
    private static let commonLetters: [ClosedRange<UInt32>] = [
        0x20...0xBEF, 0xC00...0xEFF, 0x1000...0x137F, 0x1780...0x17D7, 0x1C90...0x1CBF, 0x1E00...0x1EFF, 0x2010...0x205E, 0x20A0...0x20BF,
        0x2100...0x27BF, 0x3000...0x9FFF, 0xAC00...0xD7A3, 0xFF01...0xFFEE, 0x1F300...0x1FAFF,
    ]

    /// Whether an option's label is seen whole: on one row of the pop-up, and on two of the page, where options are half as wide.
    static func holdsOption(_ label: String) -> Bool {
        !label.contains("\n") && rows(label, letters: optionLetters, isCode: false, most: 2, countsHeight: false) <= 2
    }

    /// - Parameter countsHeight: Whether writing that stands on taller rows counts as more of them.
    static func rows(_ text: String, letters: Int, isCode: Bool = true, most: Int = .max, countsHeight: Bool = true) -> Int {
        guard letters > 3 else { return most == .max ? most : most + 1 }
        // A letter that does not fit leaves up to its own width empty at a row's end.
        let room = Double(letters - 1)
        func width(_ letter: Character) -> Double {
            if letter.isASCII { return isCode ? 1 : letter.isUppercase || "mw%@&#".contains(letter) ? 1.6 : letter.isNumber ? 1.25 : 1 }
            // Letter by letter of what it is made of: a font draws joined emoji apart when it does not know the group.
            return letter.unicodeScalars.reduce(0) { all, sign in
                switch sign.properties.generalCategory {
                case .nonspacingMark, .enclosingMark, .format: all
                default: all + (commonLetters.contains { $0.contains(sign.value) } ? 2.4 : room)
                }
            }
        }
        /// Fills row after row with pieces that stay together. A piece longer than a row is broken.
        func fill(_ line: Substring, endsPiece: (Character) -> Bool) -> Int {
            var rows = 1, used = 0.0, piece = 0.0, blank = 0.0
            func place() {
                guard piece > 0 else { return }
                if used > 0, used + blank + piece > room { rows += 1; used = 0 } else { used += blank }
                blank = 0
                let more = max(0, ((used + piece) / room).rounded(.up) - 1)
                rows += Int(more)
                used = more == 0 ? used + piece : piece - more * room
                piece = 0
            }
            for letter in line {
                if letter == " " { place(); blank += 1 } else { piece += width(letter); if endsPiece(letter) { place() } }
                guard rows <= most else { return rows }
            }
            place()
            return rows
        }
        var total = 0
        for written in text.split(separator: "\n", omittingEmptySubsequences: false) {
            // Blanks in a row are drawn as one long word with the words beside them.
            let line = written.contains("  ") ? Substring(written.replacingOccurrences(of: "  ", with: "__").replacingOccurrences(of: "_ ", with: "__")) : written
            var rows = fill(line) { _ in false }
            // Where the text system ends a row inside a long word is its own to decide: after a "/", after a "-", or after any sign.
            if rows > 1, line.contains(where: { $0 != " " && !$0.isLetter && !$0.isNumber }) {
                rows = max(rows, fill(line) { $0 == "/" }, fill(line) { $0 == "-" }, fill(line) { !$0.isLetter && !$0.isNumber })
                if line.split(separator: " ").contains(where: { $0.reduce(0) { $0 + width($1) } > room }) { rows += 1 }
            }
            // Other writing and emoji stand on taller rows.
            if countsHeight, line.unicodeScalars.contains(where: { (0x0590...0x1FFF).contains($0.value) || $0.value >= 0x2600 }) { rows += (rows + 1) / 2 }
            total += rows
            guard total <= most else { return most + 1 }
        }
        return total
    }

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
