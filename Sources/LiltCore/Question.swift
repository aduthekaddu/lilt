import Foundation

/// A question from `lilt ask`: some words and one to three buttons. It travels as JSON in a
/// distributed notification, as `ExternalActivityRequest` does, and is validated here before it
/// becomes an `Activity`. The id it is answered under is the request's (`CommandReply.requestKey`),
/// which the asking process makes up, so an answer to one question never reaches another.
public struct QuestionRequest: Codable, Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var symbol: String?
    public var accent: String?
    /// The labels, in the order shown.
    public var buttons: [String]
    /// The process that waits for the answer. The question leaves the island when it ends.
    public var process: Int32

    public init(title: String, subtitle: String? = nil, symbol: String? = nil, accent: String? = nil,
                buttons: [String], process: Int32) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.accent = accent
        self.buttons = buttons
        self.process = process
    }

    public static let notificationName = "dev.lilt.question"
    /// The `source` of a question's activity, which its presses are routed by.
    public static let source = "question"
    public static let defaultSymbol = "questionmark.circle.fill"
    public static let maximumButtons = GenericContent.maximumShownActions
    public static let maximumLabelLength = 24

    public func encoded() throws -> String { try ExternalActivityRequest.encode(self) }

    public static func decode(_ text: String) throws -> QuestionRequest { try ExternalActivityRequest.decode(QuestionRequest.self, text) }

    public static func activityID(for request: String) -> ActivityID { ActivityID("question:\(request)") }

    /// Builds the activity that asks, enforcing every limit. `request` is the id the question is
    /// answered under. An action's id is its button's place, from 0.
    public func activity(for request: String, now: Date) throws -> Activity {
        // The words follow the rules of any activity from a script.
        let words = try ExternalActivityRequest(action: .upsert, id: request, title: title, subtitle: subtitle,
                                                symbol: symbol ?? Self.defaultSymbol, accent: accent).activity(now: now)
        guard case .generic(var content) = words.content else { preconditionFailure("a script's activity is generic") }
        guard (1...Self.maximumButtons).contains(buttons.count) else {
            throw ExternalActivityRequest.ValidationError.invalid(field: "button", reason: "give one to \(Self.maximumButtons)")
        }
        content.actions = try buttons.enumerated().map { index, label in
            let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw ExternalActivityRequest.ValidationError.invalid(field: "button", reason: "needs a label") }
            guard title.count <= Self.maximumLabelLength else {
                throw ExternalActivityRequest.ValidationError.invalid(field: "button", reason: "longer than \(Self.maximumLabelLength) characters")
            }
            return ActivityAction(id: String(index), title: title, symbol: nil)
        }
        return Activity(id: Self.activityID(for: request), source: Self.source, priority: .urgent, content: .generic(content),
                        startedAt: now, holdsPeek: true)
    }
}

/// How `lilt ask` waits. It is told everything the command hears and says when the wait is over.
/// The time the script gave the user is not its business: the command ends the wait then.
/// The question may be on the island of more than one Lilt. The first answer from any of them
/// ends the wait; without one, the wait lasts while any Lilt still asks.
public struct QuestionWait: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case reply(CommandReply.Outcome)
        /// A Lilt that asked the question quit or crashed.
        case liltEnded(Int32)
        /// Lilt had `CommandReply.timeout` to say that it asks the question.
        case replyOverdue
    }

    public enum End: Equatable, Sendable {
        case pressed(Int)
        case dismissed
        /// The time the script gave the user is over.
        case timedOut
        case liltEnded
        case refused(String)
        /// No Lilt said anything.
        case noReply
    }

    private let buttons: Int
    private let listeners: Int?
    private var asking: Set<Int32> = []
    private var refusals: [String] = []
    /// How many Lilts have said whether they ask.
    private var replies = 0
    private var isOverdue = false
    private var oneEnded = false

    /// `listeners` is how many Lilts the question went to, or nil when nobody knows.
    public init(buttons: Int, listeners: Int?) {
        self.buttons = buttons
        self.listeners = listeners
    }

    public mutating func hear(_ event: Event) -> End? {
        switch event {
        case .reply(.asking(let process, _)):
            asking.insert(process)
            replies += 1
        case .reply(.pressed(let index)):
            // A place the question does not have is not an answer to it.
            if (0..<buttons).contains(index) { return .pressed(index) }
        case .reply(.dismissed):
            return .dismissed
        case .reply(.refused(let reason)):
            refusals.append(reason)
            replies += 1
        case .reply:
            break
        case .liltEnded(let process):
            if asking.remove(process) != nil { oneEnded = true }
        case .replyOverdue:
            isOverdue = true
        }
        // Over when no Lilt asks and none can still say that it does.
        guard asking.isEmpty, isOverdue || listeners.map({ replies >= $0 }) == true else { return nil }
        return oneEnded ? .liltEnded : refusals.first.map(End.refused) ?? .noReply
    }
}
