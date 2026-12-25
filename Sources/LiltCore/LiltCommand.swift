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

    /// The notification to post. `userInfo` does not carry a pid. The command adds that, when
    /// one was named, in the same place it always has.
    public struct Delivery: Equatable, Sendable {
        public var name: String
        public var object: String?
        public var userInfo: [String: String]
        /// `lilt state` posts, then waits for the debug file. Nothing else does.
        public var waitsForDebugState: Bool

        public init(name: String, object: String? = nil, userInfo: [String: String] = [:], waitsForDebugState: Bool = false) {
            self.name = name
            self.object = object
            self.userInfo = userInfo
            self.waitsForDebugState = waitsForDebugState
        }
    }

    /// What a command that worked prints. `warning` goes to stderr.
    public struct Report: Equatable, Sendable {
        public var warning: String?

        public init(warning: String? = nil) {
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
    /// when no answer came. A Lilt from before replies never answers, so silence is not a failure.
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
        case nil: return Report()
        }
    }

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

        case "timer":
            guard positional.count >= 2, let seconds = CommandDuration.parse(positional[1]), seconds.isFinite, seconds >= 1,
                  seconds <= 86_400 else {
                throw Refusal(message: "timer needs a duration from 1s to 24h, such as 5m", status: usageStatus)
            }
            let label = positional.count > 2 ? positional[2...].joined(separator: " ") : "Timer"
            return Delivery(name: "dev.lilt.command", object: "timer:\(Int(seconds.rounded())):\(label)")

        case "open", "expand":
            return Delivery(name: "dev.lilt.command", object: "expand")
        case "close", "collapse":
            return Delivery(name: "dev.lilt.command", object: "collapse")
        case "toggle":
            return Delivery(name: "dev.lilt.command", object: "toggle")
        case "settings":
            return Delivery(name: "dev.lilt.command", object: "settings")
        case "state":
            return Delivery(name: "dev.lilt.debug", object: "state", waitsForDebugState: true)

        default:
            throw Refusal(message: "unknown command '\(command)'\n\n\(usage)", status: usageStatus)
        }
    }
}
