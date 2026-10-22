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
                 every running Lilt is addressed.

The command exits 0 when the request was sent, either to a Lilt that was found running or because the lookup could not tell. Exit 0 does not confirm that Lilt showed the request.
lilt state still waits for an answer and fails if none comes.
Lilt shows up to 16 activities from scripts at once and ignores further ones until one ends.

Examples:
  lilt activity start build --title "Building" --symbol hammer.fill --progress 0.2
  lilt activity update build --title "Building" --symbol hammer.fill --progress 0.8 --subtitle "Linking"
  lilt activity end build
  lilt timer 25m Focus
"""

func fail(_ message: String, status: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("lilt: \(message)\n".utf8))
    exit(status)
}

func post(_ name: String, object: String? = nil, userInfo: [String: Any]? = nil) {
    var info = userInfo ?? [:]
    if let target { info[CommandAddress.key] = Int(target) }
    DistributedNotificationCenter.default().postNotificationName(Notification.Name(name), object: object,
                                                                 userInfo: info.isEmpty ? nil : info, deliverImmediately: true)
    // Give the notification a moment to leave before the process exits.
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}

func deliver(_ delivery: LiltCommand.Delivery) {
    // `lilt state` remembers the file's date before posting, then waits for a newer answer.
    let watched: (url: URL, before: Date)?
    if delivery.waitsForDebugState {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.lilt.Lilt/debug-state.json")
        let before = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        watched = (url, before)
    } else {
        watched = nil
    }
    var info: [String: Any] = [:]
    for (key, value) in delivery.userInfo { info[key] = value }
    post(delivery.name, object: delivery.object, userInfo: info.isEmpty ? nil : info)
    guard let watched else { return }
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
        if let modified = try? FileManager.default.attributesOfItem(atPath: watched.url.path)[.modificationDate] as? Date,
           modified > watched.before, let text = try? String(contentsOf: watched.url, encoding: .utf8) {
            print(text)
            exit(0)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    fail("no answer; is Lilt running with `defaults write dev.lilt.Lilt LiltDebugInterface -bool true`?")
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
guard !args.isEmpty else { print(usage); exit(0) }

// A wrong command is refused inside `LiltCommand` before it looks for a running Lilt.
// `post` is unchanged: it still attaches `--pid`.
do {
    try LiltCommand.run(positional: args, options: opts, target: target,
                        lookup: { LiltProcesses.lookup(matching: target) }, now: Date(), usage: usage) { deliver($0) }
} catch let refusal {
    fail(refusal.message, status: refusal.status)
}
