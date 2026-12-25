import Foundation
import LiltCore

// The `lilt` command: publish live activities and drive the island from scripts.

let usage = """
usage:
  lilt activity start <id> --title <text> [--subtitle <text>] [--symbol <sf-symbol>]
                           [--progress <0-1>] [--countdown <duration>] [--accent #RRGGBB]
                           [--priority background|ambient|active|urgent] [--expires <duration>]
                           [--client <name>] [--quiet]
  lilt activity update <id> --title <text> [same options]   replaces the activity whole;
                           fails if there is none with this id
  lilt activity end <id> [--client <name>]
  lilt timer <duration> [label]          durations: 90, 90s, 5m, 1h30m
  lilt timer list [--json]                each timer's id, time left, state and label
  lilt timer cancel <id>
  lilt open | close | toggle | settings
  lilt state                              needs the LiltDebugInterface default
  lilt version                            the version of this command

Global option, anywhere in the arguments:
  --pid <pid>    address the command to the Lilt with this process id; other running
                 instances ignore it. Without it, LILT_PID is used if set; otherwise
                 every running Lilt is addressed.

Exit status:
  0   Lilt took the request
  1   Lilt is not running, or it refused the request; the reason is on stderr
  2   the command is wrong
Lilt answers at once. If no answer comes within a second, because Lilt is busy or older than
this command, the command exits 0: the request was sent, but nothing confirms it. lilt timer
list, lilt timer cancel and lilt state need the answer and fail without one.
Lilt shows up to 16 activities from scripts and 8 timers at once and refuses further ones
until one ends.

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

/// Posts the request and waits for the answer of the Lilts it goes to. Nil when none came in
/// time: Lilt may be busy, or from before it answered.
func send(_ delivery: LiltCommand.Delivery, to listeners: Int) -> CommandReply.Outcome? {
    let request = UUID().uuidString
    var info: [String: Any] = delivery.userInfo
    info[CommandReply.requestKey] = request
    if let target { info[CommandAddress.key] = Int(target) }

    let center = DistributedNotificationCenter.default()
    var answers: [CommandReply.Outcome] = []
    let observer = center.addObserver(forName: Notification.Name(CommandReply.notificationName), object: request, queue: nil) { reply in
        if let outcome = CommandReply.outcome(in: reply.userInfo) { answers.append(outcome) }
    }
    defer { center.removeObserver(observer) }
    center.postNotificationName(Notification.Name(delivery.name), object: delivery.object, userInfo: info, deliverImmediately: true)

    let deadline = Date().addingTimeInterval(CommandReply.timeout)
    while Date() < deadline {
        if let outcome = CommandReply.settled(answers, listeners: listeners) {
            // The next command in a script may update the same activity. Leaving any earlier
            // would have Lilt refuse it.
            if delivery.name == ExternalActivityRequest.notificationName {
                Thread.sleep(forTimeInterval: ExternalActivityRequest.minimumUpdateInterval)
            }
            return outcome
        }
        RunLoop.current.run(mode: .default, before: deadline)
    }
    return answers.first
}

func deliver(_ delivery: LiltCommand.Delivery, to listeners: Int) -> CommandReply.Outcome? {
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
    let outcome = send(delivery, to: listeners)
    guard let watched else { return outcome }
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
if parsed.wantsVersion {
    // The kernel's path for this process has any link on the PATH resolved.
    let path = LiltProcesses.executablePath(ProcessInfo.processInfo.processIdentifier)
    print("lilt \(AppVersion.display(commandAt: path ?? ""))")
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
do {
    let report = try LiltCommand.run(positional: args, options: opts, target: target,
                                     lookup: { LiltProcesses.lookup(matching: target) }, now: Date(), usage: usage, send: deliver)
    if let output = report.output { print(output) }
    if let warning = report.warning { FileHandle.standardError.write(Data("lilt: warning: \(warning)\n".utf8)) }
} catch let refusal {
    fail(refusal.message, status: refusal.status)
}
