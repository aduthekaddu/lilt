import Foundation

/// `lilt activity start | update | end`, apart from the process around it. It builds the
/// request from the parsed options, checks every limit and only then hands the encoded
/// payload to `post`. The command supplies a `post` that sends the distributed notification;
/// tests supply one that records, so "nothing was sent" is something they can assert directly.
public enum ActivityCommand {
    /// Why the command stopped, worded for a person reading stderr.
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var message: String

        public init(_ message: String) {
            self.message = message
        }

        public var description: String { message }
    }

    /// Runs one activity command. Throws `Failure` without calling `post` when the action, an
    /// option or the size of the encoded request is wrong; calls `post` once otherwise.
    public static func run(action: String, id: String, options: [String: String], now: Date,
                           post: (String) -> Void) throws(Failure) {
        var request = ExternalActivityRequest(action: action == "end" ? .end : .upsert, id: id, client: options["client"])
        if action != "end" {
            guard action == "start" || action == "update" else { throw Failure("unknown action '\(action)'") }
            request.title = options["title"]
            request.subtitle = options["subtitle"]
            request.symbol = options["symbol"]
            request.progress = options["progress"].map { Double($0) ?? .nan }
            request.countdown = options["countdown"].map { CommandDuration.parse($0) ?? .nan }
            request.accent = options["accent"]
            request.priority = options["priority"]
            request.expiresIn = options["expires"].map { CommandDuration.parse($0) ?? .nan }
            request.alert = options["quiet"] == nil ? (action == "start") : false
            if action == "update" {
                guard request.title != nil else {
                    throw Failure("update needs --title as well (activities are replaced whole)")
                }
                request.mustExist = true
            }
        }
        let payload: String
        do {
            if request.action == .upsert {
                _ = try request.activity(now: now)
            } else {
                _ = try request.activityID()
            }
            // The size check lives in `encoded()`, so nothing past this line can be too large.
            payload = try request.encoded()
        } catch {
            throw Failure(String(describing: error))
        }
        post(payload)
    }
}

/// Durations as the command line spells them: "90", "90s", "5m", "1h30m".
public enum CommandDuration {
    /// Seconds, or nil when the text is not a duration or is not positive.
    public static func parse(_ text: String) -> Double? {
        if let plain = Double(text) { return plain.isFinite ? plain : nil }
        var total = 0.0
        var number = ""
        for character in text {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            guard let value = Double(number) else { return nil }
            switch character {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: return nil
            }
            number = ""
        }
        if !number.isEmpty { return nil }
        return total > 0 ? total : nil
    }
}
