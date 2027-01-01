import Foundation

/// One question of an agent, with the answers it offers.
public struct AgentQuestion: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public var label: String
        public var detail: String
        /// The label as the agent wrote it, which it wants back. `label` also shows signs that are hard to see.
        var answer: String

        public init(_ label: String, detail: String = "", answer: String? = nil) {
            self.label = label
            self.detail = detail
            self.answer = answer ?? label
        }
    }

    public var text: String
    public var header: String
    public var options: [Option]
    public var allowsSeveral: Bool

    /// The rows its words take. More than `AgentPeek.mostQuestionRows` are not asked on the island.
    public var rows: Int { AgentPeek.rows(text, letters: AgentPeek.questionLetters, isCode: false) }
    /// The room for it on the page, and the size of its letters.
    public var onPage: (height: Double, letters: Double) { rows > 2 ? (58, 11.5) : (rows == 2 ? 40 : 34, 13.5) }

    public init(text: String, header: String = "", options: [Option], allowsSeveral: Bool = false) {
        self.text = text
        self.header = header
        self.options = options
        self.allowsSeveral = allowsSeveral
    }
}

/// Something an agent waits for the user to decide.
public struct AgentRequest: Equatable, Sendable, Identifiable {
    public enum Subject: Equatable, Sendable {
        case permission(AgentToolCall, warning: String?)
        /// One to four questions, answered one after the other. `picks` holds the options chosen for each.
        case questions([AgentQuestion], picks: [[Int]], position: Int)
        case plan(String)

        /// How much there is to read.
        var length: Int {
            switch self {
            case .questions: 0
            case .plan(let plan): plan.utf8.count
            case .permission(let call, _):
                call.details.reduce(0) { $0 + $1.utf8.count } + {
                    switch call.stage {
                    case .command(let command): command.text.utf8.count
                    case .diff(let diff): diff.lines.reduce(0) { $0 + $1.text.utf8.count }
                    default: 0
                    }
                }()
            }
        }
    }

    /// Where it can be allowed, and for how long. The island can deny every request.
    public enum Allow: Equatable, Sendable {
        /// Here, this one time.
        case once
        /// Here, this one time or from now on.
        case always
        /// Only in the agent's own window.
        case inItsWindow
    }

    public var id: String
    public var subject: Subject
    /// Answers in the user's own words, in case nobody is there to take them in the end.
    var own: [AgentRemark] = []
    public var allow: Allow

    public init(id: String, subject: Subject, allow: Allow = .once) {
        self.id = id
        self.subject = subject
        self.allow = allow
    }

    /// What the buttons on screen now answer: this request, or one of its questions.
    public var asks: String {
        if case .questions(_, _, let position) = subject { "\(id)#\(position)" } else { id }
    }

    func isAbout(_ call: AgentToolCall) -> Bool {
        switch subject {
        case .permission(let asked, _): asked.isSame(as: call)
        case .questions: call.isQuestion
        case .plan: call.isPlan
        }
    }

    /// The question on screen now.
    public var question: AgentQuestion? {
        guard case .questions(let all, _, let position) = subject, all.indices.contains(position) else { return nil }
        return all[position]
    }

    /// The options picked for the question on screen now.
    public var picked: [Int] {
        guard case .questions(_, let picks, let position) = subject, picks.indices.contains(position) else { return [] }
        return picks[position]
    }
}

/// What the user typed for an agent, and the line of its change it is about.
public struct AgentRemark: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var file: String
        public var number: Int?
        public var text: String
        /// Which row of the change it is, because several can have the same text. The agent is not told.
        public var row: Int?

        public init(file: String, number: Int?, text: String, row: Int? = nil) {
            self.file = file
            self.number = number
            self.text = text
            self.row = row
        }

        /// "IslandModel.swift:42"
        public var name: String { AgentText.fileName(file) + (number.map { ":\($0)" } ?? "") }
    }

    /// The text field sends no more than this.
    public static let maximumLetters = 6000
    /// Claude puts a text of more than 10,000 letters from a hook in a file, and may not read it.
    static let mostInOneHook = 9000

    /// How many letters are too many for one note.
    public static func excess(_ words: String) -> Int { max(0, words.trimmingCharacters(in: .whitespacesAndNewlines).count - maximumLetters) }

    public var words: String
    public var line: Line?

    public init(_ words: String, line: Line? = nil) {
        self.words = String(words.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumLetters))
        self.line = line
    }

    /// The words with what they are about, as the agent reads them.
    var told: String {
        guard let line else { return words }
        let place = line.file + (line.number.map { ", line \($0)" } ?? "")
        return "About \(place):\n> \(line.text.trimmingCharacters(in: .whitespaces).prefix(300))\n\(words)"
    }

    static func told(_ remarks: [AgentRemark]) -> String { remarks.map(\.told).joined(separator: "\n\n") }
}

/// How words the user types on the island get to an agent.
public enum AgentReach: Equatable, Sendable {
    /// Instead of Allow: they say no to what it asks, and what to do. Or they are the user's own answer to its question. The text
    /// names the request (`AgentRequest.asks`).
    case answer(String)
    /// It works, and hears them with the end of its next step.
    case nextStep
    /// Its turn is over, and they start the next one.
    case wake
}

/// What the user decided.
public enum AgentAnswer: Equatable, Sendable {
    case allow
    case always
    case deny
    /// The user's own words. To an agent that asks for something they also mean no.
    case say(String)
    /// The options chosen for each question, in the agent's own words.
    case answers([[String]])
    /// Lilt gives no answer, so the agent asks in its own window.
    case elsewhere
}

/// Points out what a command does that is hard to take back. It informs; it never decides.
public enum AgentCommandWarning {
    public static func text(for command: String) -> String? {
        let words = command.lowercased()
        func has(_ pattern: String) -> Bool { words.range(of: pattern, options: .regularExpression) != nil }
        if has(#"\b(mkfs|diskutil\s+(erase|partition)|dd\s+.*of=/dev/)"#) { return "Can erase a disk" }
        if has(#"(curl|wget)\b[^|;&]*\|\s*(sudo\s+)?(ba|z|da)?sh\b"#) { return "Runs code from the internet" }
        if has(#"\brm\s+(-\w+\s+)*-\w*[rf]"#) || has(#"\bfind\b.*\s-delete\b"#) { return "Deletes files for good" }
        if has(#"\bgit\s+push\b.*(\s-f\b|--force)"#) { return "Overwrites the remote branch" }
        if has(#"\bgit\s+(reset\s+--hard|clean\s+-\w*f|checkout\s+--\s|restore\s)"#) { return "Drops uncommitted changes" }
        if has(#"\b(drop\s+(table|database|schema)|truncate\s+table|migrate\s+reset|db\s+push\s+.*--force)"#) { return "Deletes data" }
        if has(#"\b(terraform|tofu)\s+(apply|destroy)|\bkubectl\s+delete|\bmigrate\s+deploy"#) { return "Changes live systems" }
        if has(#"\b(npm|pnpm|yarn|cargo|gem)\s+publish|\btwine\s+upload|\bgh\s+release\s+create"#) { return "Publishes to everyone" }
        if has(#"(^|[;&|]\s*)sudo\b"#) { return "Runs as administrator" }
        return nil
    }
}
