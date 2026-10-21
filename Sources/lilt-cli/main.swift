import Foundation
import LiltCore

// The `lilt` command: publish live activities and drive the island from scripts.

let usage = """
usage:
  lilt activity start <id> --title <text> [--subtitle <text>] [--symbol <sf-symbol>]
                           [--progress <0-1>] [--countdown <duration>] [--accent #RRGGBB]
                           [--priority background|ambient|active|urgent] [--expires <duration>]
                           [--client <name>] [--quiet]
  lilt activity update <id> --title <text> [same options]   replaces the activity whole
  lilt activity end <id> [--client <name>]
  lilt timer <duration> [label]          durations: 90, 90s, 5m, 1h30m
  lilt open | close | toggle | settings
  lilt state                              needs the LiltDebugInterface default

Global option, anywhere in the arguments:
  --pid <pid>    address the command to the Lilt with this process id; other running
                 instances ignore it. Without it, LILT_PID is used if set; otherwise
                 every running Lilt hears the command.

Examples:
  lilt activity start build --title "Building" --symbol hammer.fill --progress 0.2
  lilt activity update build --title "Building" --symbol hammer.fill --progress 0.8 --subtitle "Linking"
  lilt activity end build
  lilt timer 25m Focus
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("lilt: \(message)\n".utf8))
    exit(2)
}

func post(_ name: String, object: String? = nil, userInfo: [String: Any]? = nil) {
    var info = userInfo ?? [:]
    if let target { info[CommandAddress.key] = Int(target) }
    DistributedNotificationCenter.default().postNotificationName(Notification.Name(name), object: object,
                                                                 userInfo: info.isEmpty ? nil : info, deliverImmediately: true)
    // Give the notification a moment to leave before the process exits.
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}

// Global and command options in one pass (`CommandLineOptions`), so an option's value is
// never mistaken for `--pid`.
let parsed: CommandLineOptions
do {
    parsed = try CommandLineOptions.parse(Array(CommandLine.arguments.dropFirst()))
} catch {
    fail(error.description)
}
if parsed.wantsHelp {
    print(usage)
    exit(0)
}
// Every option must belong to the command: a misspelt one fails rather than being ignored.
do {
    try parsed.checkOptions()
} catch {
    fail("\(error.description)\n\n\(usage)")
}
let args = parsed.positional
let opts = parsed.options
var target = parsed.pid
if target == nil, let text = ProcessInfo.processInfo.environment[CommandAddress.environmentVariable], !text.isEmpty {
    guard let value = CommandAddress.parse(text) else { fail("\(CommandAddress.environmentVariable) is not a process id") }
    target = value
}
guard let command = args.first else { print(usage); exit(0) }

switch command {
case "activity":
    guard args.count >= 3 else { fail("activity needs an action and an id\n\n\(usage)") }
    guard args.count == 3 else { fail("unexpected argument '\(args[3])'") }
    // Everything but the posting is in `ActivityCommand`, where tests can watch what is posted.
    do {
        try ActivityCommand.run(action: args[1], id: args[2], options: opts, now: Date()) { payload in
            post(ExternalActivityRequest.notificationName, userInfo: [ExternalActivityRequest.payloadKey: payload])
        }
    } catch {
        fail(String(describing: error))
    }

case "timer":
    guard args.count >= 2, let seconds = CommandDuration.parse(args[1]), seconds.isFinite, seconds >= 1, seconds <= 86_400 else {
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

default:
    fail("unknown command '\(command)'\n\n\(usage)")
}
