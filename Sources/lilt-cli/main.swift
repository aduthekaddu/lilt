import Foundation
import LiltCore

// The `lilt` command: publish live activities and drive the island from scripts.

let usage = """
usage:
  lilt activity start <id> --title <text> [--subtitle <text>] [--symbol <sf-symbol>]
                           [--progress <0-1>] [--countdown <duration>] [--accent #RRGGBB]
                           [--priority background|ambient|active|urgent] [--expires <duration>]
                           [--client <name>] [--quiet]
  lilt activity update <id> [same options]
  lilt activity end <id> [--client <name>]
  lilt timer <duration> [label]          durations: 90, 90s, 5m, 1h30m
  lilt open | close | toggle | settings
  lilt state                              needs the LiltDebugInterface default

Examples:
  lilt activity start build --title "Building" --symbol hammer.fill --progress 0.2
  lilt activity update build --progress 0.8 --subtitle "Linking"
  lilt activity end build
  lilt timer 25m Focus
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("lilt: \(message)\n".utf8))
    exit(2)
}

/// Parses "90", "90s", "5m", "1h30m" into seconds.
func duration(_ text: String) -> Double? {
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

func post(_ name: String, object: String? = nil, userInfo: [String: Any]? = nil) {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name(name), object: object,
                                                                 userInfo: userInfo, deliverImmediately: true)
    // Give the notification a moment to leave before the process exits.
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}

func options(_ args: ArraySlice<String>) -> [String: String] {
    var result: [String: String] = [:]
    var iterator = args.makeIterator()
    while let arg = iterator.next() {
        guard arg.hasPrefix("--") else { fail("unexpected argument '\(arg)'") }
        let key = String(arg.dropFirst(2))
        if key == "quiet" {
            result[key] = "1"
            continue
        }
        guard let value = iterator.next() else { fail("--\(key) needs a value") }
        result[key] = value
    }
    return result
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(0) }

switch command {
case "activity":
    guard args.count >= 3 else { fail("activity needs an action and an id\n\n\(usage)") }
    let action = args[1]
    let id = args[2]
    let opts = options(args[3...])
    var request = ExternalActivityRequest(action: action == "end" ? .end : .upsert, id: id, client: opts["client"])
    if action != "end" {
        guard action == "start" || action == "update" else { fail("unknown action '\(action)'") }
        request.title = opts["title"]
        request.subtitle = opts["subtitle"]
        request.symbol = opts["symbol"]
        request.progress = opts["progress"].map { Double($0) ?? .nan }
        request.countdown = opts["countdown"].map { duration($0) ?? .nan }
        request.accent = opts["accent"]
        request.priority = opts["priority"]
        request.expiresIn = opts["expires"].map { duration($0) ?? .nan }
        request.alert = opts["quiet"] == nil ? (action == "start") : false
        if action == "update", request.title == nil {
            fail("update needs --title as well (activities are replaced whole)")
        }
    }
    do {
        if request.action == .upsert {
            _ = try request.activity(now: Date())
        } else {
            _ = try request.activityID()
        }
        post(ExternalActivityRequest.notificationName, userInfo: [ExternalActivityRequest.payloadKey: try request.encoded()])
    } catch {
        fail(String(describing: error))
    }

case "timer":
    guard args.count >= 2, let seconds = duration(args[1]), seconds.isFinite, seconds >= 1, seconds <= 86_400 else {
        fail("timer needs a duration from 1s to 24h, such as 5m")
    }
    let label = args.count > 2 ? args[2...].joined(separator: " ") : "Timer"
    post("dev.lilt.command", object: "timer:\(Int(seconds.rounded())):\(label)")

case "open", "expand":
    post("dev.lilt.command", object: "expand")
case "close", "collapse":
    post("dev.lilt.command", object: "collapse")
case "toggle":
    post("dev.lilt.command", object: "toggle")
case "settings":
    post("dev.lilt.command", object: "settings")

case "state":
    let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.lilt.Lilt/debug-state.json")
    let before = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
    post("dev.lilt.debug", object: "state")
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
        if let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, modified > before,
           let text = try? String(contentsOf: url, encoding: .utf8) {
            print(text)
            exit(0)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    fail("no answer; is Lilt running with `defaults write dev.lilt.Lilt LiltDebugInterface -bool true`?")

case "help", "-h", "--help":
    print(usage)

default:
    fail("unknown command '\(command)'\n\n\(usage)")
}
