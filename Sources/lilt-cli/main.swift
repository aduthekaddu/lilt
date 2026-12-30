import Darwin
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
                           starts it, with a warning, if there is none with this id
  lilt activity end <id> [--client <name>]
  lilt timer <duration> [label]          durations: 90, 90s, 5m, 1h30m
  lilt timer list [--json]                each timer's id, time left, state and label
  lilt timer cancel <id>
  lilt ask <question> [--button <label>]...  asks the person at the Mac, waits, and prints the
                                         label they press; one to three buttons, OK without any
           [--subtitle <text>] [--symbol <sf-symbol>] [--accent #RRGGBB]
           [--timeout <duration>]        without it, waits as long as it takes
  lilt run [--title <text>] [--symbol <sf-symbol>] -- <command> [argument]...
                                         runs the command as it is and shows it, then its result
  lilt hook [--agent <name>] [--socket <path>]
                                         reads AI coding agent hook JSON from stdin and streams it to Lilt
  lilt agent install|uninstall <claude|gemini|agy|copilot|opencode|all> [--cli <path>]
  lilt agent status                       shows installed AI coding agent hooks
  lilt open | close | toggle | settings
  lilt state                              what the island shows, as JSON; for developing Lilt,
                                         needs its diagnostics turned on (see the README)
  lilt version                            the version of this command

Global option, anywhere in the arguments:
  --pid <pid>    address the command to the Lilt with this process id; other running
                 instances ignore it. Without it, LILT_PID is used if set; otherwise
                 every running Lilt is addressed.

Exit status:
  0   Lilt took the request
  1   Lilt is not running, or it refused the request; the reason is on stderr
  2   the command is wrong
lilt ask exits with 0 for the first button, 1 for any other button and 3 without an answer: it was
closed, the time ran out, or Lilt quit, is not running or refused the question.
lilt run exits as its command does, whether Lilt is running or not. 127 means that the command was
not found and 126 that it could not be started.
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
  lilt ask "Deploy to production?" --button Deploy --button "Not now" --timeout 10m && ./deploy
  lilt run -- make test
"""

func fail(_ message: String, status: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("lilt: \(message)\n".utf8))
    exit(status)
}

func warn(_ message: String) {
    FileHandle.standardError.write(Data("lilt: warning: \(message)\n".utf8))
}

/// Posts the request under a new one-time id and gives `heard` what is answered under that id,
/// until the returned observer is removed.
func post(_ delivery: LiltCommand.Delivery, heard: @escaping (CommandReply.Outcome) -> Void) -> NSObjectProtocol {
    let request = UUID().uuidString
    var info: [String: Any] = delivery.userInfo
    info[CommandReply.requestKey] = request
    if let target { info[CommandAddress.key] = Int(target) }

    let center = DistributedNotificationCenter.default()
    let observer = center.addObserver(forName: Notification.Name(CommandReply.notificationName), object: request, queue: nil) { reply in
        if let outcome = CommandReply.outcome(in: reply.userInfo) { heard(outcome) }
    }
    center.postNotificationName(Notification.Name(delivery.name), object: delivery.object, userInfo: info, deliverImmediately: true)
    return observer
}

/// Waits until `result` has a value, or until `timeout` is over and returns nil. Nothing here
/// polls: `result` is read again after whatever wakes the run loop. The time is system uptime,
/// which setting the clock does not move.
func wait<Result>(atMost timeout: TimeInterval?, for result: () -> Result?) -> Result? {
    let start = ProcessInfo.processInfo.systemUptime
    while true {
        if let result = result() { return result }
        let left = timeout.map { start + $0 - ProcessInfo.processInfo.systemUptime } ?? .infinity
        if left <= 0 { return nil }
        CFRunLoopRunInMode(.defaultMode, left, true)
    }
}

/// Posts the request and waits for the answer of the Lilts it goes to. Nil when it is not settled
/// in time: a Lilt may be busy, or from before it answered.
func send(_ delivery: LiltCommand.Delivery, to listeners: Int?, timeout: TimeInterval = CommandReply.timeout) -> CommandReply.Outcome? {
    var answers: [CommandReply.Outcome] = []
    let observer = post(delivery) { if delivery.isAnswered(by: $0) { answers.append($0) } }
    defer { DistributedNotificationCenter.default().removeObserver(observer) }
    return wait(atMost: timeout) { CommandReply.settled(answers, listeners: listeners) }
        ?? CommandReply.settled(answers, listeners: listeners, isOverdue: true)
}

/// Lilt 1.0.0 writes its state to a file instead of answering. Nil unless a Lilt this command is
/// for wrote it since `sent`.
func writtenState(since sent: Date) -> CommandReply.Outcome? {
    let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.lilt.Lilt/debug-state.json")
    guard let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, modified >= sent,
          let data = try? Data(contentsOf: url),
          let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          target == nil || state["pid"] as? Int == target.map(Int.init) else { return nil }
    return .state(String(decoding: data, as: UTF8.self))
}

func deliver(_ delivery: LiltCommand.Delivery, to listeners: Int?) -> CommandReply.Outcome? {
    let sent = Date()
    if let outcome = send(delivery, to: listeners) {
        // The next command in a script may update the same activity. Leaving any earlier
        // would have Lilt refuse it.
        if delivery.name == ExternalActivityRequest.notificationName {
            Thread.sleep(forTimeInterval: ExternalActivityRequest.minimumUpdateInterval)
        }
        return outcome
    }
    return delivery.name == LiltCommand.debugNotificationName ? writtenState(since: sent) : nil
}

/// Posts the question and waits until there is an answer or can be none. A reply and the end of a
/// Lilt that asks wake the run loop. When this process ends first, however it does, Lilt sees that
/// and takes the question away.
func wait(for question: LiltCommand.Question) -> QuestionWait.End {
    let asked = ProcessInfo.processInfo.systemUptime
    var progress = QuestionWait(buttons: question.buttons, listeners: question.listeners)
    var end: QuestionWait.End?
    var lilts: [ProcessWatch] = []
    func hear(_ event: QuestionWait.Event) {
        if end == nil { end = progress.hear(event) }
    }
    let observer = post(question.delivery) { outcome in
        hear(.reply(outcome))
        guard case .asking(let lilt, let warning) = outcome else { return }
        if let warning { warn(warning) }
        if let watch = ProcessWatch(lilt, onEnd: { _ in hear(.liltEnded(lilt)) }) {
            lilts.append(watch)
        } else {
            hear(.liltEnded(lilt))
        }
    }
    defer { DistributedNotificationCenter.default().removeObserver(observer) }
    if let end = wait(atMost: CommandReply.timeout, for: { end }) { return end }
    hear(.replyOverdue)
    return wait(atMost: question.timeout.map { asked + $0 - ProcessInfo.processInfo.systemUptime }, for: { end }) ?? .timedOut
}

/// Turns this process into the command, which so has its process id, its terminal, its files and
/// its signals, and hands its exit status to whoever waits for it. `count` arguments, from the
/// last one back, are the command, and they are passed on byte for byte.
func become(theLast count: Int) -> Never {
    let command = CommandLine.unsafeArgv + (Int(CommandLine.argc) - count)
    execvp(command[0]!, command)
    let problem = errno
    // As shells do.
    fail("\(String(cString: command[0]!)): \(problem == ENOENT ? "command not found" : String(cString: strerror(problem)))",
         status: problem == ENOENT ? 127 : 126)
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

/// Streams a single coding-agent hook payload from stdin to Lilt's local Unix socket.
/// Exits 0 cleanly (with protocol fail-safe output if needed) when Lilt is not running.
func runHook(options: [String: String]) -> Never {
    let rawInput = FileHandle.standardInput.readData(ofLength: AgentHookProtocol.maxPayloadBytes)
    guard !rawInput.isEmpty else { exit(0) }

    let env = ProcessInfo.processInfo.environment
    let agentName = options["agent"]
    let agentKind = agentName.map(AgentKind.init(rawIdentifier:)) ?? .claude

    let outbound: Data
    if let parsedPayload = (try? JSONSerialization.jsonObject(with: rawInput)) as? [String: Any] {
        var envelope: [String: Any] = [
            "cwd": FileManager.default.currentDirectoryPath,
            "payload": parsedPayload,
        ]
        if let agentName, !agentName.isEmpty { envelope["agent"] = agentName }
        if let bundle = env["__CFBundleIdentifier"], !bundle.isEmpty { envelope["bundle_id"] = bundle }
        if let term = env["TERM_PROGRAM"], !term.isEmpty { envelope["term_program"] = term }
        outbound = (try? JSONSerialization.data(withJSONObject: envelope)) ?? rawInput
    } else {
        outbound = rawInput
    }

    let socketPath = options["socket"] ?? AgentHookInstaller.socketPath()
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        let fallback = AgentHookProtocol.offlineFallback(for: agentKind, payloadData: outbound)
        if !fallback.isEmpty { FileHandle.standardOutput.write(fallback) }
        exit(0)
    }
    defer { close(fd) }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
    guard pathBytes.count <= maxLen else { exit(0) }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen + 1) { dst in
            for (i, byte) in pathBytes.enumerated() { dst[i] = CChar(bitPattern: byte) }
            dst[pathBytes.count] = 0
        }
    }

    let connected = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        let fallback = AgentHookProtocol.offlineFallback(for: agentKind, payloadData: outbound)
        if !fallback.isEmpty { FileHandle.standardOutput.write(fallback) }
        exit(0)
    }

    var framed = outbound
    if framed.last != 0x0A { framed.append(0x0A) }
    framed.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var sent = 0
        while sent < framed.count {
            let n = Darwin.write(fd, base.advanced(by: sent), framed.count - sent)
            if n > 0 { sent += n }
            else if errno == EINTR { continue }
            else { break }
        }
    }

    var response = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n > 0 { response.append(contentsOf: chunk[0..<n]) }
        else if n == 0 { break }
        else if errno == EINTR { continue }
        else { break }
    }
    // Only forward actual approval decisions to stdout, not fire-and-forget acks.
    if !response.isEmpty {
        let trimmed = String(decoding: response, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != "{\"ok\":true}" {
            FileHandle.standardOutput.write(response)
        }
    }
    exit(0)
}

func runAgentAdmin(args: [String], options: [String: String]) -> Never {
    guard let verb = args.first else {
        fail("agent expects install, uninstall, or status")
    }
    switch verb {
    case "status":
        for target in AgentHookTarget.allCases {
            let state = AgentHookInstaller.isInstalled(target) ? "installed" : "not installed"
            print("\(target.cliAlias)\t\(state)\t~/\(target.relativeConfigPath)")
        }
        exit(0)

    case "install", "uninstall":
        let rawTargets = Array(args.dropFirst())
        guard !rawTargets.isEmpty else {
            fail("agent \(verb) needs an agent name (claude, gemini, agy, copilot, opencode, or all)")
        }
        let targets: [AgentHookTarget]
        if rawTargets.contains(where: { $0.lowercased() == "all" }) {
            targets = AgentHookTarget.allCases
        } else {
            var resolved: [AgentHookTarget] = []
            for item in rawTargets {
                guard let target = AgentHookTarget(argument: item) else {
                    fail("unknown agent '\(item)' (use claude, gemini, agy, copilot, opencode, or all)")
                }
                resolved.append(target)
            }
            targets = resolved
        }

        let cliPath: String = {
            if let explicit = options["cli"], !explicit.isEmpty { return explicit }
            if let selfPath = LiltProcesses.executablePath(ProcessInfo.processInfo.processIdentifier), !selfPath.isEmpty {
                return selfPath
            }
            return AgentHookInstaller.resolvedCLIPath()
        }()

        for target in targets {
            do {
                if verb == "install" {
                    try AgentHookInstaller.install(target, cliPath: cliPath)
                    print("installed \(target.title) hooks in ~/\(target.relativeConfigPath)")
                } else {
                    try AgentHookInstaller.uninstall(target)
                    print("removed \(target.title) hooks from ~/\(target.relativeConfigPath)")
                }
            } catch {
                fail("\(target.title): \(error.localizedDescription)", status: 1)
            }
        }
        exit(0)

    default:
        fail("unknown agent subcommand '\(verb)' (use install, uninstall, or status)")
    }
}

// A wrong command is refused inside `LiltCommand` before it looks for a running Lilt.
let lookup = { LiltProcesses.lookup(matching: target) }
let process = ProcessInfo.processInfo.processIdentifier
do {
    let report: LiltCommand.Report
    switch args[0] {
    case "hook":
        runHook(options: opts)
    case "agent":
        runAgentAdmin(args: Array(args.dropFirst()), options: opts)
    case "run":
        if let warning = try LiltCommand.announceRun(parsed, process: process, target: target, lookup: lookup, now: Date(),
                                                     send: { send($0, to: $1, timeout: CommandRun.replyTimeout) }) { warn(warning) }
        become(theLast: parsed.command?.count ?? 0)
    case "ask":
        report = try LiltCommand.ask(parsed, process: process, target: target, lookup: lookup, now: Date(), wait: wait(for:))
    default:
        report = try LiltCommand.run(positional: args, options: opts, target: target, lookup: lookup, now: Date(), usage: usage, send: deliver)
    }
    if let output = report.output { print(output) }
    if let warning = report.warning { warn(warning) }
    exit(report.status)
} catch let refusal {
    fail(refusal.message, status: refusal.status)
}
