import Darwin
import Foundation
import LiltCore

/// `lilt hook`, `lilt statusline` and `lilt agent`: the coding agents' side of the island.
enum AgentCommands {
    /// Passes on what an agent reports. Whatever goes wrong here, the agent must go on as if Lilt were not there.
    static func hook(options: [String: String]) -> Never {
        guard isatty(STDIN_FILENO) == 0 else { fail("hook takes an agent's report from the standard input") }
        let agent = AgentKind(rawIdentifier: options["agent"] ?? "claude")
        let payload = FileHandle.standardInput.readDataToEndOfFile()
        if options["listen"] != nil { listen(payload, agent: agent, options: options) }
        guard let (message, socket) = send(payload, agent: agent, options: options), let event = AgentHookProtocol.parse(data: message),
              event.isBlocking || event.canCarryWords else { exit(0) }
        // The agent waits for the person now, until Lilt closes the connection. Where it does not wait for anyone, only words that
        // are there already go along, and Lilt closes the connection at once.
        let answer = AgentHookProtocol.decode(LocalSocket.readToEnd(socket, within: event.isBlocking ? nil : 2))
        FileHandle.standardOutput.write(AgentHookProtocol.output(answer, agent: agent, payload: payload))
        exit(0)
    }

    /// Stays in the background after a turn of Claude, asleep, until the person writes something on the island. Ending with 2
    /// wakes Claude with the words. Lilt lets go of it when the next turn starts or the session leaves the island.
    private static func listen(_ payload: Data, agent: AgentKind, options: [String: String]) -> Never {
        guard agent == .claude, AgentHookProtocol.canBeWoken(payload), let (_, socket) = send(payload, agent: agent, options: options, listens: true),
              case .say(let words) = AgentHookProtocol.decode(LocalSocket.readToEnd(socket)) else { exit(0) }
        FileHandle.standardError.write(Data((AgentHookProtocol.note(words) + "\n").utf8))
        exit(2)
    }

    /// Claude tells its plan's limits, and how full its memory is, only to a status line. This one passes
    /// them on, and shows the status line the user had before.
    static func statusLine(options: [String: String]) -> Never {
        let payload = FileHandle.standardInput.readDataToEndOfFile()
        if var fields = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] {
            fields["event"] = "status"
            if let status = try? JSONSerialization.data(withJSONObject: fields) { _ = send(status, agent: .claude, options: options) }
        }
        guard let command = options["then"] else { exit(0) }
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardInput = input
        signal(SIGPIPE, SIG_IGN)
        guard (try? process.run()) != nil else { exit(0) }
        try? input.fileHandleForWriting.write(contentsOf: payload)
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        exit(process.terminationStatus)
    }

    private static func send(_ payload: Data, agent: AgentKind, options: [String: String], listens: Bool = false) -> (message: Data, socket: Int32)? {
        guard let socket = LocalSocket.connect(options["socket"] ?? AgentHookInstaller.socketPath()) else { return nil }
        let surroundings = Surroundings()
        guard let message = AgentHookProtocol.message(agent: agent, payload: payload, folder: FileManager.default.currentDirectoryPath,
                                                      place: surroundings.place, process: surroundings.agent, listens: listens),
              LocalSocket.write(message, to: socket) else { return nil }
        return (message, socket)
    }

    // MARK: - Connecting

    private enum Verb: String { case install, uninstall, restore }

    private struct Refusal: Error, LocalizedError {
        let errorDescription: String?
    }

    static func connect(_ arguments: [String], options: [String: String]) -> Never {
        let names = AgentHookTarget.allCases.map(\.argument).joined(separator: ", ")
        let home = options["home"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.homeDirectoryForCurrentUser
        let path = options["cli"] ?? LiltProcesses.executablePath(ProcessInfo.processInfo.processIdentifier) ?? AgentHookInstaller.cliPath()
        if arguments.first == "status" {
            for target in AgentHookTarget.allCases {
                let state = switch AgentHookInstaller.status(target, cliPath: path, home: home) {
                case .current: "connected"
                case .outdated: "connected by another version; install it again"
                case .absent: target.isPresent(home: home) ? "not connected" : "not on this Mac"
                }
                print("\(target.argument)\t\(state)\t~/\(target.configPath)")
            }
            exit(0)
        }
        guard let verb = arguments.first.flatMap(Verb.init) else { fail("agent expects install, uninstall, restore or status") }
        let wanted = arguments.dropFirst()
        guard !wanted.isEmpty else { fail("agent \(verb) needs the name of an agent (\(names)) or all") }
        let targets = !wanted.contains("all") ? wanted.map { name in
            guard let target = AgentHookTarget(argument: name) else { fail("unknown agent '\(name)' (use \(names) or all)") }
            return target
        } : AgentHookTarget.allCases.filter { target in
            switch verb {
            case .install: target.isPresent(home: home)
            case .uninstall: true
            case .restore: AgentHookInstaller.lastCopy(target, home: home) != nil
            }
        }
        // One file that cannot be changed does not keep the other agents waiting.
        var problems = 0
        for target in targets {
            do { print("\(target.title): \(try carryOut(verb, target, cliPath: path, home: home, options: options))") } catch {
                complain("\(target.title): \(error.localizedDescription)")
                problems += 1
            }
        }
        exit(problems == 0 ? 0 : 1)
    }

    /// Makes one change to one agent's settings, or only says what it would be.
    private static func carryOut(_ verb: Verb, _ target: AgentHookTarget, cliPath: String, home: URL, options: [String: String]) throws -> String {
        let edit: AgentSettingsEdit
        switch verb {
        case .install: edit = .connect(cliPath: cliPath)
        case .uninstall: edit = .disconnect
        case .restore:
            guard let copy = AgentHookInstaller.lastCopy(target, home: home) else { throw Refusal(errorDescription: "Lilt has not changed its settings, so there is no copy to put back.") }
            edit = .restore(copy)
        }
        let change = try AgentHookInstaller.change(target, edit, home: home)
        guard change.changesSomething else { return "nothing to change in \(change.path)" }
        if options["dry-run"] != nil { return "this would change, and nothing has yet.\n\(change.text)" }
        if verb == .restore, options["force"] == nil, !AgentHookInstaller.isUntouched(target, home: home) {
            throw Refusal(errorDescription: """
                its settings have changed since Lilt wrote them, and putting the copy back undoes that too.
                \(change.text)
                Add --force to put it back all the same. lilt agent uninstall \(target.argument) takes out only Lilt.
                """)
        }
        try AgentHookInstaller.apply(change, home: home)
        let undo = "lilt agent restore \(target.argument) undoes it."
        return switch verb {
        case .install: "connected (\(change.path)). \(undo)"
        case .uninstall: "disconnected (\(change.path)). \(undo)"
        case .restore: "its settings are as they were (\(change.path))."
        }
    }
}

/// The agent that ran this command, and the window it runs in, found by walking up the processes.
private struct Surroundings {
    private(set) var agent: Int32?
    private(set) var place: [String: String] = [:]

    init() {
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "timeout", "gtimeout"]
        var process = getppid(), app: String?
        for _ in 0..<32 where process > 1 {
            guard let (parent, name, tty) = Self.look(at: process) else { break }
            if agent == nil, !shells.contains(name) { agent = process }
            if place["tty"] == nil, let tty { place["tty"] = tty }
            // The topmost one is the app with the window. Those below it are its helpers.
            if let path = LiltProcesses.executablePath(process), let end = path.range(of: ".app/Contents/") { app = path[..<end.lowerBound] + ".app" }
            process = parent
        }
        let environment = ProcessInfo.processInfo.environment
        // Nothing leads from a tmux session to the terminal that shows it, but tmux keeps the name it was started from.
        place["bundle_id"] = app.flatMap { Bundle(path: $0)?.bundleIdentifier } ?? environment["__CFBundleIdentifier"]
        place["term_program"] = environment["TERM_PROGRAM"]
        if let tmux = environment["TMUX"], let pane = environment["TMUX_PANE"] {
            place["tmux_pane"] = pane
            place["tmux_socket"] = tmux.split(separator: ",").first.map(String.init)
        }
    }

    private static func look(at process: Int32) -> (parent: Int32, name: String, tty: String?)? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let device = info.kp_eproc.e_tdev
        return (info.kp_eproc.e_ppid, name, device == -1 ? nil : devname(device, S_IFCHR).map { String(cString: $0) })
    }
}
