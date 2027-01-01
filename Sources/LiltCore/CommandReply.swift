import Foundation

/// What Lilt answers to one request from the `lilt` command. The command puts a one-time id in
/// its request under `requestKey`, and Lilt posts a distributed notification whose object is that
/// id, so only the command that asked hears it. A request has one answer, except a question, which
/// has `asking` and then its end. Both sides use this type; it travels as JSON.
///
/// Old and new versions work together: a Lilt from before replies ignores the id and stays
/// silent, and a request without an id, which an older command sends, is not answered.
public struct CommandReply: Codable, Equatable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        /// Lilt took the request. `warning` is something the sender should know all the same.
        case accepted(warning: String? = nil)
        case refused(reason: String)
        /// The answer to `lilt timer list`, oldest first.
        case timers([Timer])
        /// The answer to `lilt state`: what the island shows, as JSON text.
        case state(String)
        /// The answer to `lilt doctor`.
        case health(HealthReport)
        /// Lilt has put the question of `lilt ask` to the user. `process` is that Lilt, whose end
        /// means that no answer will come. `pressed` or `dismissed` follows under the same id.
        case asking(process: Int32, warning: String? = nil)
        /// The user pressed the button with this place among the question's buttons, from 0.
        case pressed(Int)
        /// The user closed the question without an answer.
        case dismissed
    }

    /// One timer, as `lilt timer list` shows it. `--json` prints these fields.
    public struct Timer: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable {
            case running, paused, finished
        }

        public var id: String
        public var label: String
        public var remainingSeconds: Int
        public var state: State

        public init(id: String, label: String, remainingSeconds: Int, state: State) {
            self.id = id
            self.label = label
            self.remainingSeconds = remainingSeconds
            self.state = state
        }

        /// The timer `activity` shows, or nil when it shows something else, or a timer the user
        /// has stopped.
        public init?(_ activity: Activity, now: Date) {
            guard case .timer(let timer) = activity.content else { return nil }
            let state: State
            switch timer.phase {
            case .running: state = .running
            case .paused: state = .paused
            case .finished: state = .finished
            case .stopped: return nil
            }
            // Rounded up, so a running timer never reads 0.
            self.init(id: activity.id.rawValue, label: timer.label,
                      remainingSeconds: Int(timer.remaining(at: now).rounded(.up)),
                      state: state)
        }
    }

    public static let notificationName = "dev.lilt.reply"
    public static let requestKey = "reply"
    public static let payloadKey = "payload"
    /// Raised when the meaning of a reply changes. A command drops a version it does not know.
    public static let currentVersion = 1
    /// How long the command waits for an answer.
    public static let timeout: TimeInterval = 1

    public var version: Int
    public var outcome: Outcome

    public init(_ outcome: Outcome, version: Int = currentVersion) {
        self.version = version
        self.outcome = outcome
    }

    /// The id a request asks to be answered under, or nil when it carries none.
    public static func requestID(in userInfo: [AnyHashable: Any]?) -> String? {
        guard let text = userInfo?[requestKey] as? String, UUID(uuidString: text) != nil else { return nil }
        return text
    }

    /// The reply notification's userInfo.
    public func userInfo() throws -> [String: String] {
        [Self.payloadKey: String(decoding: try JSONEncoder().encode(self), as: UTF8.self)]
    }

    /// The outcome a reply notification carries, or nil when this version cannot read it. That
    /// counts as no answer. A reason and a warning are for the terminal, so they come out
    /// `printable`. A state keeps its lines and its length.
    public static func outcome(in userInfo: [AnyHashable: Any]?) -> Outcome? {
        guard let text = userInfo?[payloadKey] as? String,
              let reply = try? JSONDecoder().decode(CommandReply.self, from: Data(text.utf8)),
              reply.version == currentVersion else { return nil }
        switch reply.outcome {
        case .refused(let reason): return .refused(reason: printable(reason))
        case .accepted(let warning): return .accepted(warning: warning.map { printable($0) })
        case .asking(let process, let warning): return .asking(process: process, warning: warning.map { printable($0) })
        case .state(let text):
            return .state(text.split(separator: "\n", omittingEmptySubsequences: false).map { printable(String($0), upTo: .max) }.joined(separator: "\n"))
        case .timers, .health, .pressed, .dismissed: return reply.outcome
        }
    }

    /// `text` as the command prints it: on one line, without control characters, and cut to
    /// `length`. Any process of the user can make up an answer. The length is in Unicode scalars,
    /// because one character can hold any number of them. Lilt's own words, and every name that it
    /// takes, fit the default.
    static func printable(_ text: String, upTo length: Int = 1000) -> String {
        let line = text.components(separatedBy: unprintable).joined(separator: " ").unicodeScalars
        return line.count <= length ? String(line) : String(line.prefix(length - 1)) + "…"
    }

    /// Foundation counts the invisible joiners and tags inside emoji and Persian words as control
    /// characters. They move nothing on the terminal.
    private static let unprintable = CharacterSet.controlCharacters.union(.newlines)
        .subtracting(CharacterSet(charactersIn: "\u{200C}\u{200D}")).subtracting(CharacterSet(charactersIn: "\u{E0020}"..."\u{E007F}"))

    /// What `answers` settle so far for a request sent to `listeners` Lilts, or nil while it is
    /// still open. One Lilt that took the request is enough. A refusal counts once every one has
    /// answered, because a silent one may have taken the request. When nobody knows how many
    /// there are (`listeners` is nil), it counts once answers are overdue, as all that is known.
    public static func settled(_ answers: [Outcome], listeners: Int?, isOverdue: Bool = false) -> Outcome? {
        if let taken = answers.first(where: { if case .refused = $0 { false } else { true } }) { return taken }
        let isComplete = listeners.map { answers.count >= $0 } ?? isOverdue
        return isComplete ? answers.first : nil
    }
}
