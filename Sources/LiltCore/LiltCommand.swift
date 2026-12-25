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
    /// The notifications Lilt listens for, besides `ExternalActivityRequest.notificationName`.
    public static let notificationName = "dev.lilt.command"
    public static let debugNotificationName = "dev.lilt.debug"

    /// The notification to post. `userInfo` does not carry a pid. The command adds that, when
    /// one was named, in the same place it always has.
    public struct Delivery: Equatable, Sendable {
        public var name: String
        public var object: String?
        public var userInfo: [String: String]
        /// Why the command fails when no answer comes. Nil for a request that Lilt 1.0.0, which
        /// never answers, carries out all the same.
        public var unanswered: String?

        public init(name: String, object: String? = nil, userInfo: [String: String] = [:], unanswered: String? = nil) {
            self.name = name
            self.object = object
            self.userInfo = userInfo
            self.unanswered = unanswered
        }
    }

    /// What a command that worked prints: `output` on stdout, `warning` on stderr.
    public struct Report: Equatable, Sendable {
        public var output: String?
        public var warning: String?

        public init(output: String? = nil, warning: String? = nil) {
            self.output = output
            self.warning = warning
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
    /// `send` is given how many Lilts the request goes to and returns what they answered, or nil
    /// when no answer came. A Lilt from before replies never answers, so silence is a failure
    /// only for a request that says so (`Delivery.unanswered`).
    public static func run(positional: [String], options: [String: String], target: Int32?, lookup: () -> LiltLookup,
                           now: Date, usage: String,
                           send: (Delivery, Int) -> CommandReply.Outcome?) throws(Refusal) -> Report {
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
        case nil:
            if let message = delivery.unanswered { throw Refusal(message: message, status: failureStatus) }
            return Report()
        }
    }

    /// One line a timer: id, time left, state and label. Nil, and so no line at all, without timers.
    private static func text(_ timers: [CommandReply.Timer]) -> String? {
        guard !timers.isEmpty else { return nil }
        let rows = timers.map { timer in
            let (hours, minutes, seconds) = (timer.remainingSeconds / 3600, timer.remainingSeconds / 60 % 60, timer.remainingSeconds % 60)
            let left = hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
            // Any local process can name a timer. Its label stays on its line and sends the
            // terminal no control codes.
            let label = timer.label.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
            return (id: timer.id, left: left, state: timer.state.rawValue, label: label)
        }
        let idWidth = rows.map(\.id.count).max() ?? 0
        let leftWidth = rows.map(\.left.count).max() ?? 0
        return rows.map { row in
            row.id.padding(toLength: idWidth, withPad: " ", startingAt: 0) + "  "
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
            return Delivery(name: notificationName, object: "timers", unanswered: tooOldToAnswer)

        case "timer" where positional.dropFirst().first == "cancel":
            guard positional.count == 3 else {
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
        case "settings":
            return Delivery(name: notificationName, object: "settings")
        case "state":
            return Delivery(name: debugNotificationName, object: "state",
                            unanswered: "Lilt did not answer. lilt state is for developing Lilt and works only with its diagnostics "
                                + "turned on; the README says how.")

        default:
            throw Refusal(message: "unknown command '\(positional.joined(separator: " "))'\n\n\(usage)", status: usageStatus)
        }
    }
}
