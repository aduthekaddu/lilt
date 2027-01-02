import Foundation

/// One `lilt` invocation after its arguments have been parsed.
///
/// Building the notification, deciding whether a running Lilt was found, and turning Lilt's
/// answer into what the command prints and its exit status live here. The command supplies
/// `send`, which posts the distributed notification and waits for the answer. Tests supply a
/// `send` that records and a lookup of their own, so "nothing was sent" is a list they can
/// check. A wrong command is refused before that decision, with `usageStatus`.
public enum LiltCommand {
    /// The status a wrong command has always used.
    public static let usageStatus: Int32 = 2
    /// No Lilt is running, or Lilt refused the request. Different from `usageStatus`, so a script
    /// can tell a wrong command from one Lilt could not carry out.
    public static let failureStatus: Int32 = 1
    /// `lilt ask` has no answer, for whatever reason. It has a status of its own because 1 is an
    /// answer there: any button but the first.
    public static let unansweredStatus: Int32 = 3
    /// The notifications Lilt listens for, besides `ExternalActivityRequest.notificationName`.
    public static let notificationName = "dev.lilt.command"
    public static let debugNotificationName = "dev.lilt.debug"

    /// The notification to post. `userInfo` does not carry a pid. The command adds that, when
    /// one was named, in the same place it always has.
    public struct Delivery: Equatable, Sendable {
        public var name: String
        public var object: String?
        public var userInfo: [String: String]
        /// What a Lilt that takes the request sends back.
        public var answer: Answer
        /// Why the command fails when no answer comes. Nil for a request that Lilt 1.0.0, which
        /// never answers, carries out all the same.
        public var unanswered: String?
        /// How long to wait for the answer.
        public var timeout = CommandReply.timeout

        public enum Answer: Equatable, Sendable {
            case accepted, timers, state, health
        }

        public init(name: String, object: String? = nil, userInfo: [String: String] = [:], answer: Answer = .accepted,
                    unanswered: String? = nil) {
            self.name = name
            self.object = object
            self.userInfo = userInfo
            self.answer = answer
            self.unanswered = unanswered
        }

        /// Whether `outcome` answers this request, as a refusal always does. One of another kind
        /// counts as no answer.
        public func isAnswered(by outcome: CommandReply.Outcome) -> Bool {
            switch outcome {
            case .refused: true
            case .accepted: answer == .accepted
            case .timers: answer == .timers
            case .state: answer == .state
            case .health: answer == .health
            case .asking, .pressed, .dismissed: false
            }
        }
    }

    /// What a command that worked prints, `output` on stdout and `warning` on stderr, and the
    /// status it exits with.
    public struct Report: Equatable, Sendable {
        public var output: String?
        public var warning: String?
        public var status: Int32

        public init(output: String? = nil, warning: String? = nil, status: Int32 = 0) {
            self.output = output
            self.warning = warning
            self.status = status
        }
    }

    public struct Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        public var message: String
        public var status: Int32

        public init(message: String, status: Int32) {
            self.message = message
            self.status = status
        }

        public var description: String { message }
    }

    /// Validates the command, then asks `lookup`, and calls `send` once when a running Lilt was
    /// found or the lookup could not tell. A lookup that worked and found no Lilt is refused
    /// without sending. `lookup` is asked after validation, so a wrong command never depends on
    /// which processes exist. `target` is the pid from `--pid` or `LILT_PID`, already parsed.
    ///
    /// `send` is given how many Lilts the request goes to, or nil when nobody knows, and returns
    /// what they answered (`Delivery.isAnswered(by:)`), or nil when no answer came. A Lilt from
    /// before replies never answers, so silence is a failure only for a request that says so
    /// (`Delivery.unanswered`).
    public static func run(positional: [String], options: [String: String], target: Int32?, lookup: () -> LiltLookup,
                           now: Date, usage: String,
                           send: (Delivery, Int?) -> CommandReply.Outcome?) throws(Refusal) -> Report {
        let delivery = try delivery(for: positional, options: options, now: now, usage: usage)
        let audience = LiltAudience.resolve(target: target, lookup: lookup())
        if let message = audience.refusal {
            throw Refusal(message: message, status: failureStatus)
        }
        switch send(delivery, audience.listeners) {
        case .refused(let reason): throw Refusal(message: reason, status: failureStatus)
        case .accepted(let warning): return Report(warning: warning)
        case .timers(let timers): return Report(output: options["json"] == nil ? text(timers) : json(timers))
        case .state(let text): return Report(output: text)
        case .health(let health):
            return Report(output: options["json"] == nil ? health.text : health.json, status: health.hasFailed ? failureStatus : 0)
        // Only `ask` is answered with the first three.
        case .asking, .pressed, .dismissed, nil:
            if let message = delivery.unanswered { throw Refusal(message: message, status: failureStatus) }
            return Report()
        }
    }

    /// A question ready to be sent.
    public struct Question: Equatable, Sendable {
        public var delivery: Delivery
        public var buttons: Int
        /// How long the user has to answer. Nil is as long as it takes.
        public var timeout: TimeInterval?
        /// How many Lilts it goes to. Nil when nobody knows.
        public var listeners: Int?
    }

    /// `lilt ask`: validates the question and hands it to `wait`, which sends it and returns how
    /// the wait for the user ended. `process` is the asking process. The report prints the label
    /// of the button that was pressed, as the script wrote it.
    public static func ask(_ arguments: CommandLineOptions, process: Int32, target: Int32?, lookup: () -> LiltLookup, now: Date,
                           wait: (Question) -> QuestionWait.End) throws(Refusal) -> Report {
        guard arguments.positional.count == 2 else {
            throw Refusal(message: arguments.positional.count < 2 ? "ask needs a question, such as lilt ask \"Deploy?\" --button Yes --button No"
                                       : "unexpected argument '\(arguments.positional[2])'; put the question in quotes", status: usageStatus)
        }
        let timeout = arguments.options["timeout"].map { CommandDuration.parse($0) ?? .nan }
        if let timeout, !(1...86_400).contains(timeout) {
            throw Refusal(message: "timeout: must be 1 second to 24 hours", status: usageStatus)
        }
        let labels = arguments.buttons.isEmpty ? ["OK"] : arguments.buttons
        let request = QuestionRequest(title: arguments.positional[1], subtitle: arguments.options["subtitle"],
                                      symbol: arguments.options["symbol"], accent: arguments.options["accent"],
                                      buttons: labels, process: process)
        let payload: String
        do {
            _ = try request.activity(for: "check", now: now)
            payload = try request.encoded()
        } catch {
            throw Refusal(message: String(describing: error), status: usageStatus)
        }
        let audience = LiltAudience.resolve(target: target, lookup: lookup())
        if let message = audience.refusal { throw Refusal(message: message, status: unansweredStatus) }

        let delivery = Delivery(name: QuestionRequest.notificationName, userInfo: [ExternalActivityRequest.payloadKey: payload])
        let reason: String
        switch wait(Question(delivery: delivery, buttons: labels.count, timeout: timeout, listeners: audience.listeners)) {
        case .pressed(let index): return Report(output: labels[index], status: index == 0 ? 0 : 1)
        case .dismissed: reason = "the question was closed without an answer"
        case .timedOut: reason = "no answer within \(arguments.options["timeout"] ?? "the time given")"
        case .liltEnded: reason = "Lilt quit before the question was answered"
        case .refused(let why): reason = why
        case .noReply: reason = tooOldToAnswer
        }
        throw Refusal(message: reason, status: unansweredStatus)
    }

    /// `lilt run`: tells Lilt about the command that this process is about to become. Throws only
    /// for a wrong command. Whatever is the matter with Lilt, the command must run, so that comes
    /// back as a warning. `send` waits for the answer, but not long (`CommandRun.replyTimeout`).
    public static func announceRun(_ arguments: CommandLineOptions, process: Int32, target: Int32?, lookup: () -> LiltLookup, now: Date,
                                   send: (Delivery, Int?) -> CommandReply.Outcome?) throws(Refusal) -> String? {
        guard arguments.positional.count == 1, let name = arguments.command?.first else {
            throw Refusal(message: "run needs -- and then a command, such as lilt run -- make test", status: usageStatus)
        }
        // A title the script chose is checked. The command's own name is made to fit.
        let ownName = String((name as NSString).lastPathComponent.prefix(ExternalActivityRequest.maximumTitleLength))
        let title = arguments.options["title"] ?? (ownName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Command" : ownName)
        let request = ExternalActivityRequest(action: .run, id: UUID().uuidString, client: "run", title: title, subtitle: "Running",
                                              symbol: arguments.options["symbol"] ?? CommandRun.symbol, process: process)
        let payload: String
        do {
            _ = try request.activity(now: now)
            payload = try request.encoded()
        } catch {
            throw Refusal(message: String(describing: error), status: usageStatus)
        }
        let audience = LiltAudience.resolve(target: target, lookup: lookup())
        if case .absent = audience { return "Lilt is not running, so it does not show this command" }
        let delivery = Delivery(name: ExternalActivityRequest.notificationName, userInfo: [ExternalActivityRequest.payloadKey: payload])
        switch send(delivery, audience.listeners) {
        case .refused(let reason): return reason
        case .accepted(let warning): return warning
        default: return nil
        }
    }

    /// One line a timer: id, time left, state and label. Nil, and so no line at all, without timers.
    /// Any local process can name a timer, or make up a list, so nothing in it spoils the table.
    private static func text(_ timers: [CommandReply.Timer]) -> String? {
        guard !timers.isEmpty else { return nil }
        let rows = timers.map { timer in
            let time = max(0, timer.remainingSeconds)
            let (hours, minutes, seconds) = (time / 3600, time / 60 % 60, time % 60)
            let left = hours > 0 ? String(format: "%ld:%02ld:%02ld", hours, minutes, seconds) : String(format: "%ld:%02ld", minutes, seconds)
            return (id: CommandReply.printable(timer.id, upTo: 24), left: left, state: timer.state.rawValue,
                    label: CommandReply.printable(timer.label))
        }
        let idWidth = rows.map(\.id.count).max() ?? 0
        let leftWidth = rows.map(\.left.count).max() ?? 0
        return rows.map { row in
            row.id + String(repeating: " ", count: idWidth - row.id.count) + "  "
                + String(repeating: " ", count: leftWidth - row.left.count) + row.left + "  "
                + row.state.padding(toLength: CommandReply.Timer.State.finished.rawValue.count, withPad: " ", startingAt: 0) + "  "
                + row.label
        }.joined(separator: "\n")
    }

    private static func json(_ timers: [CommandReply.Timer]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(timers)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static let tooOldToAnswer = "Lilt did not answer. It may be older than this command: quit and reopen Lilt, then try again."

    private static func delivery(for positional: [String], options: [String: String], now: Date,
                                usage: String) throws(Refusal) -> Delivery {
        guard let command = positional.first else {
            throw Refusal(message: usage, status: usageStatus)
        }
        switch command {
        case "activity":
            guard positional.count >= 3 else {
                throw Refusal(message: "activity needs an action and an id\n\n\(usage)", status: usageStatus)
            }
            guard positional.count == 3 else {
                throw Refusal(message: "unexpected argument '\(positional[3])'", status: usageStatus)
            }
            var payload: String?
            do {
                try ActivityCommand.run(action: positional[1], id: positional[2], options: options, now: now) { payload = $0 }
            } catch {
                throw Refusal(message: String(describing: error), status: usageStatus)
            }
            guard let payload else {
                throw Refusal(message: "activity was not encoded", status: usageStatus)
            }
            return Delivery(name: ExternalActivityRequest.notificationName,
                            userInfo: [ExternalActivityRequest.payloadKey: payload])

        case "timer" where positional.dropFirst().first == "list":
            guard positional.count == 2 else {
                throw Refusal(message: "unexpected argument '\(positional[2])'", status: usageStatus)
            }
            return Delivery(name: notificationName, object: "timers", answer: .timers, unanswered: tooOldToAnswer)

        case "timer" where positional.dropFirst().first == "cancel":
            guard positional.count == 3, !positional[2].allSatisfy(\.isWhitespace) else {
                throw Refusal(message: "timer cancel needs one id, as lilt timer list shows it", status: usageStatus)
            }
            return Delivery(name: notificationName, object: "cancel-timer:\(positional[2])", unanswered: tooOldToAnswer)

        case "timer":
            guard positional.count >= 2, let seconds = CommandDuration.parse(positional[1]), seconds.isFinite, seconds >= 1,
                  seconds <= 86_400 else {
                throw Refusal(message: "timer needs a duration from 1s to 24h, such as 5m", status: usageStatus)
            }
            let label = positional.count > 2 ? positional[2...].joined(separator: " ") : "Timer"
            return Delivery(name: notificationName, object: "timer:\(Int(seconds.rounded())):\(label)")

        case "open", "expand":
            return Delivery(name: notificationName, object: "expand")
        case "close", "collapse":
            return Delivery(name: notificationName, object: "collapse")
        case "toggle":
            return Delivery(name: notificationName, object: "toggle")
        case "pin":
            if positional.count == 1 {
                return Delivery(name: notificationName, object: "pin")
            }
            guard positional.count == 2 else {
                throw Refusal(message: "pin takes on, off, or no argument", status: usageStatus)
            }
            switch positional[1] {
            case "on": return Delivery(name: notificationName, object: "pin:on")
            case "off": return Delivery(name: notificationName, object: "pin:off")
            default: throw Refusal(message: "pin takes on, off, or no argument", status: usageStatus)
            }
        case "settings":
            return Delivery(name: notificationName, object: "settings")
        case "clipboard":
            guard positional.count == 1 else {
                throw Refusal(message: "clipboard takes no arguments", status: usageStatus)
            }
            return Delivery(name: notificationName, object: "clipboard")
        case "capture-hide":
            guard positional.count == 2, CaptureHiding(argument: positional[1].lowercased()) != nil else {
                throw Refusal(message: CaptureHiding.usage, status: usageStatus)
            }
            return Delivery(name: notificationName, object: "capture-hide:\(positional[1].lowercased())")
        case "awake":
            if positional.count == 1 {
                return Delivery(name: notificationName, object: "awake")
            }
            guard positional.count == 2 else {
                throw Refusal(message: "awake takes a duration, indefinite, off, or no argument", status: usageStatus)
            }
            let arg = positional[1].lowercased()
            if arg == "off" {
                return Delivery(name: notificationName, object: "awake:off")
            }
            if arg == "indefinite" || arg == "forever" {
                return Delivery(name: notificationName, object: "awake:indefinite")
            }
            guard let seconds = CommandDuration.parse(arg), seconds >= 1, seconds <= KeepAwakeLedger.maximumDuration else {
                throw Refusal(message: "awake duration must be from 1 second to 24 hours, indefinite, or off", status: usageStatus)
            }
            return Delivery(name: notificationName, object: "awake:\(Int(seconds.rounded()))")
        case "doctor":
            guard positional.count == 1 else {
                throw Refusal(message: "unexpected argument '\(positional[1])'", status: usageStatus)
            }
            var delivery = Delivery(name: notificationName, object: "doctor", answer: .health, unanswered: tooOldToAnswer)
            // Lilt waits for the media helper before it answers.
            delivery.timeout = NowPlayingSession.answerWithin + CommandReply.timeout
            return delivery
        case "state":
            return Delivery(name: debugNotificationName, object: "state", answer: .state,
                            unanswered: "Lilt did not answer. lilt state is for developing Lilt and works only with its diagnostics "
                                + "turned on; the README says how.")

        case "version":
            throw Refusal(message: "version takes no arguments or options", status: usageStatus)

        default:
            throw Refusal(message: "unknown command '\(positional.joined(separator: " "))'\n\n\(usage)", status: usageStatus)
        }
    }
}
