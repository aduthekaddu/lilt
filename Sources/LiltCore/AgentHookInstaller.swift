import Darwin
import Foundation

/// The agents Lilt can connect with one click, or with `lilt agent install`.
public enum AgentHookTarget: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, opencode, copilot, gemini, antigravity, cursor

    public var id: String { rawValue }
    public var agent: AgentKind { AgentKind(rawIdentifier: rawValue) }

    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .copilot: "Copilot CLI"
        case .gemini: "Gemini CLI"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        }
    }

    /// The name on the command line.
    public var argument: String { self == .antigravity ? "agy" : rawValue }

    public init?(argument: String) {
        let agent = AgentKind(rawIdentifier: argument)
        guard let match = Self.allCases.first(where: { $0.agent == agent }) else { return nil }
        self = match
    }

    /// Whether the island can answer for the user. The other agents only show their work, because their
    /// hooks cannot tell a request the user has to see from one their own rules already settle.
    public var canAnswer: Bool { [.claude, .codex, .opencode].contains(self) }

    /// Where its hooks live, below the home folder.
    public var configPath: String {
        switch self {
        case .claude: ".claude/settings.json"
        case .codex: ".codex/hooks.json"
        case .opencode: ".config/opencode/plugins/lilt.js"
        case .copilot: ".copilot/hooks/lilt.json"
        case .gemini: ".gemini/settings.json"
        case .antigravity: ".gemini/config/hooks.json"
        case .cursor: ".cursor/hooks.json"
        }
    }

    /// A folder that exists once the agent was used on this Mac.
    var homePath: String {
        switch self {
        case .claude: ".claude"
        case .codex: ".codex"
        case .opencode: ".config/opencode"
        case .copilot: ".copilot"
        case .gemini: ".gemini"
        case .antigravity: ".gemini/config"
        case .cursor: ".cursor"
        }
    }

    public func isPresent(home: URL) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(homePath).path) }
}

/// Connects agents to Lilt by adding `lilt hook` to their own settings. Everything else in those files stays.
public enum AgentHookInstaller {
    public enum Status: Equatable, Sendable {
        case absent
        /// Lilt is in the agent's settings, but not the way this version writes it.
        case outdated
        case current
    }

    public enum InstallError: Error, LocalizedError, Equatable {
        case unreadable(String)
        case invalidJSON(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let path): "Could not read \(path)."
            case .invalidJSON(let path): "\(path) is not valid JSON, so Lilt left it alone."
            case .writeFailed(let reason): reason
            }
        }
    }

    // MARK: - Install, remove, look

    public static func install(_ target: AgentHookTarget, cliPath: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let file = url(target, home: home)
        if target == .opencode { return try write(Data(openCodePlugin(home: home).utf8), to: file) }
        let old = try read(file)
        try write(json(installed(target, in: old, command: command(target, cliPath: cliPath))), to: file)
    }

    public static func uninstall(_ target: AgentHookTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let file = url(target, home: home)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        if target != .opencode {
            var root = removed(target, from: try read(file))
            if target == .claude { root = withoutStatusLine(root) }
            // Copilot's file is Lilt's own, unless someone added to it.
            if target != .copilot || !root.isEmpty { return try write(json(root), to: file) }
        }
        do { try FileManager.default.removeItem(at: file) }
        catch { throw InstallError.writeFailed("Could not remove \(file.path): \(error.localizedDescription)") }
    }

    public static func status(_ target: AgentHookTarget, cliPath: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Status {
        let file = url(target, home: home)
        guard let data = try? Data(contentsOf: file) else { return .absent }
        if target == .opencode { return data == Data(openCodePlugin(home: home).utf8) ? .current : .outdated }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .absent }
        if NSDictionary(dictionary: root).isEqual(to: removed(target, from: root)) { return .absent }
        return NSDictionary(dictionary: root).isEqual(to: installed(target, in: root, command: command(target, cliPath: cliPath))) ? .current : .outdated
    }

    /// The `lilt` a hook should run: the one inside this app, or else an installed one.
    public static func cliPath(bundle: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        ([bundle?.appendingPathComponent("Contents/Helpers/lilt").path, "/Applications/Lilt.app/Contents/Helpers/lilt",
          home.appendingPathComponent(".local/bin/lilt").path, "/opt/homebrew/bin/lilt", "/usr/local/bin/lilt"] as [String?])
            .compactMap { $0 }.first(where: FileManager.default.isExecutableFile) ?? "lilt"
    }

    // MARK: - Where Lilt listens

    /// The socket Lilt.app and `lilt hook` meet at. Both ends also check that the other belongs to the same user.
    public static func socketPath(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let path = environment["LILT_SOCKET"], !path.isEmpty { return path }
        let preferred = home.appendingPathComponent("Library/Application Support/Lilt/lilt.sock").path
        // macOS allows 104 bytes for the path of a socket. The user's temporary folder is short, and closed to others.
        return preferred.utf8.count < 104 ? preferred : URL(fileURLWithPath: userTemporaryFolder()).appendingPathComponent("lilt.sock").path
    }

    private static func userTemporaryFolder() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return NSTemporaryDirectory() }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    // MARK: - What goes into the settings

    /// Seconds an agent waits for the user before it asks in its own window.
    static let patience = 3600

    static func events(_ target: AgentHookTarget) -> [String] {
        switch target {
        case .claude: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest", "Notification",
                       "SubagentStart", "SubagentStop", "Stop", "StopFailure", "Interrupt", "SessionEnd"]
        case .codex: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "SubagentStart", "SubagentStop", "Stop", "Interrupt"]
        case .copilot: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop", "SessionEnd"]
        case .gemini: ["SessionStart", "BeforeAgent", "BeforeTool", "AfterTool", "AfterAgent", "Notification", "SessionEnd"]
        case .antigravity: ["PreInvocation", "PreToolUse", "PostToolUse", "Stop"]
        case .cursor: ["sessionStart", "beforeSubmitPrompt", "preToolUse", "postToolUse", "postToolUseFailure", "subagentStart", "subagentStop", "stop", "sessionEnd"]
        case .opencode: []
        }
    }

    private static func seconds(_ event: String) -> Int {
        switch event {
        case "PermissionRequest": patience
        // Codex allows no more than three.
        case "Interrupt": 3
        default: 5
        }
    }

    static func installed(_ target: AgentHookTarget, in old: [String: Any], command: String) -> [String: Any] {
        var root = removed(target, from: old)
        func handler(_ event: String, scale: Int = 1) -> [String: Any] { ["type": "command", "command": command, "timeout": seconds(event) * scale] }
        switch target {
        case .claude, .codex, .gemini:
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            for event in events(target) {
                // Gemini counts in milliseconds.
                hooks[event] = (hooks[event] as? [Any] ?? []) + [["matcher": "*", "hooks": [handler(event, scale: target == .gemini ? 1000 : 1)]] as [String: Any]]
            }
            root["hooks"] = hooks
        case .cursor:
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            for event in events(target) { hooks[event] = (hooks[event] as? [Any] ?? []) + [["command": command, "timeout": seconds(event)] as [String: Any]] }
            root["hooks"] = hooks
            if root["version"] == nil { root["version"] = 1 }
        case .antigravity:
            var definition: [String: Any] = [:]
            for event in events(target) {
                definition[event] = event.hasSuffix("ToolUse") ? [["matcher": "*", "hooks": [handler(event)]] as [String: Any]] : [handler(event)]
            }
            root["lilt"] = definition
        case .copilot:
            // With names written like this, Copilot says in each message which event it is.
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            for event in events(target) { hooks[event] = (hooks[event] as? [Any] ?? []) + [["type": "command", "bash": command, "timeoutSec": seconds(event)] as [String: Any]] }
            root["hooks"] = hooks
            if root["version"] == nil { root["version"] = 1 }
        case .opencode: break
        }
        return root
    }

    static func removed(_ target: AgentHookTarget, from old: [String: Any]) -> [String: Any] {
        var root = old
        if let hooks = root["hooks"] as? [String: Any] {
            let rest = hooks.compactMapValues(withoutLilt)
            // An empty object the user wrote stays; one that only held Lilt goes.
            root["hooks"] = rest.isEmpty && !hooks.isEmpty ? nil : rest
            if target == .cursor || target == .copilot, rest.isEmpty, Set(root.keys) == ["version"] { root = [:] }
        }
        if target == .antigravity {
            root["lilt"] = nil
            // An earlier version wrote the events where Antigravity expects the names of hooks.
            for (event, value) in root where value is [Any] { root[event] = withoutLilt(value) }
        }
        return root
    }

    /// A list of hooks, or of groups of hooks, without Lilt's. Nil when nothing else was in it.
    private static func withoutLilt(_ value: Any) -> Any? {
        guard let entries = value as? [[String: Any]] else { return value }
        let rest = entries.compactMap { entry -> [String: Any]? in
            if isLilt(entry) { return nil }
            guard let inner = entry["hooks"] as? [[String: Any]] else { return entry }
            let kept = inner.filter { !isLilt($0) }
            if kept.isEmpty, !inner.isEmpty { return nil }
            var entry = entry
            entry["hooks"] = kept
            return entry
        }
        return rest.isEmpty && !entries.isEmpty ? nil : rest
    }

    /// Whether the command runs `lilt hook`, whatever its path and with or without quotes around it.
    static func isLilt(_ entry: [String: Any]) -> Bool {
        guard let command = entry["command"] as? String ?? entry["bash"] as? String else { return false }
        return command.range(of: #"^\s*('.*/lilt'|"[^"]*/lilt"|([^\s'"]*/)?lilt)\s+hook(\s|$)"#, options: .regularExpression) != nil
    }

    static func command(_ target: AgentHookTarget, cliPath: String) -> String { "\(quoted(cliPath)) hook --agent \(target.argument)" }

    private static func quoted(_ path: String) -> String {
        path.range(of: "^[A-Za-z0-9_./+-]+$", options: .regularExpression) != nil ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Claude's status line

    /// Whether Claude tells Lilt its plan's limits. It tells them only to a status line.
    public static func readsLimits(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let root = try? read(url(.claude, home: home)) else { return false }
        return ((root["statusLine"] as? [String: Any])?["command"] as? String).map(isStatusLine) ?? false
    }

    /// Puts Lilt in front of the status line the user has, which goes on as before, or takes Lilt out again.
    public static func setReadsLimits(_ reads: Bool, cliPath: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let file = url(.claude, home: home)
        var root = withoutStatusLine(try read(file))
        if reads {
            var line = root["statusLine"] as? [String: Any] ?? ["type": "command"]
            line["command"] = "\(quoted(cliPath)) statusline" + ((line["command"] as? String).map { " --then \(quoted($0))" } ?? "")
            root["statusLine"] = line
        }
        try write(json(root), to: file)
    }

    private static func isStatusLine(_ command: String) -> Bool {
        command.range(of: #"^\s*('.*/lilt'|([^\s'"]*/)?lilt)\s+statusline(\s|$)"#, options: .regularExpression) != nil
    }

    static func withoutStatusLine(_ old: [String: Any]) -> [String: Any] {
        var root = old
        guard var line = root["statusLine"] as? [String: Any], let command = line["command"] as? String, isStatusLine(command) else { return root }
        guard let mark = command.range(of: " statusline --then ") else {
            root["statusLine"] = nil
            return root
        }
        var own = String(command[mark.upperBound...])
        if own.hasPrefix("'"), own.hasSuffix("'"), own.count >= 2 { own = own.dropFirst().dropLast().replacingOccurrences(of: "'\\''", with: "'") }
        line["command"] = own
        root["statusLine"] = line
        return root
    }

    // MARK: - Files

    private static func url(_ target: AgentHookTarget, home: URL) -> URL {
        // Settings are often links into a dotfiles folder. Writing to the link itself would replace it with a file.
        home.appendingPathComponent(target.configPath).resolvingSymlinksInPath()
    }

    private static func read(_ file: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        guard let data = try? Data(contentsOf: file) else { throw InstallError.unreadable(file.path) }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw InstallError.invalidJSON(file.path) }
        return root
    }

    private static func json(_ root: [String: Any]) throws -> Data {
        do { return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8) }
        catch { throw InstallError.writeFailed(error.localizedDescription) }
    }

    private static func write(_ data: Data, to file: URL) throws {
        let files = FileManager.default
        do {
            let folder = file.deletingLastPathComponent()
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            // These files can hold tokens, so a file only its user may read is never open to others, not even while it is written.
            let mode = (try? files.attributesOfItem(atPath: file.path))?[.posixPermissions] as? Int ?? 0o600
            let new = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
            defer { try? files.removeItem(at: new) }
            let descriptor = open(new.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard fchmod(descriptor, mode_t(mode)) == 0, rename(new.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            throw InstallError.writeFailed("Could not write \(file.path): \(error.localizedDescription)")
        }
    }

    // MARK: - OpenCode

    /// OpenCode 2 runs plugins instead of commands. This one talks to Lilt's socket itself and never makes OpenCode wait.
    static func openCodePlugin(home: URL) -> String {
        let path = String(decoding: (try? JSONSerialization.data(withJSONObject: [socketPath(home: home, environment: [:])], options: .withoutEscapingSlashes)) ?? Data(), as: UTF8.self)
        return """
        // Written by Lilt. Turn OpenCode off in Lilt's settings to remove it.
        import { statSync } from "node:fs";
        import { createConnection } from "node:net";

        const socket = process.env.LILT_SOCKET || \(path)[0];

        // Sends one message. With `onAnswer` the connection stays open until Lilt answers or it is closed here.
        function send(folder, payload, onAnswer) {
          const link = createConnection(socket);
          const message = { agent: "opencode", cwd: folder, pid: process.pid, payload };
          let answer = "";
          link.on("error", () => {});
          // Only a Lilt of the same user may listen and answer.
          if (statSync(socket, { throwIfNoEntry: false })?.uid !== process.getuid()) link.destroy();
          link.on("connect", () => {
            const line = JSON.stringify(message) + "\\n";
            if (onAnswer) link.write(line);
            else link.end(line);
          });
          if (onAnswer) {
            link.setEncoding("utf8");
            link.on("data", (part) => (answer += part));
            link.on("end", () => {
              try {
                onAnswer(JSON.parse(answer).answer);
              } catch {}
            });
          } else {
            link.setTimeout(2000, () => link.destroy());
          }
          return link;
        }

        const clip = (value) =>
          typeof value === "string" ? value.slice(0, 60000)
          : Array.isArray(value) ? value.map(clip)
          : value && typeof value === "object" ? Object.fromEntries(Object.entries(value).map(([key, inner]) => [key, clip(inner)]))
          : value;

        // Lilt never asks for what it was not sent whole.
        const isLong = (value) =>
          typeof value === "string" ? value.length > 60000 : value !== null && typeof value === "object" && Object.values(value).some(isLong);

        export default {
          id: "lilt",
          async setup(ctx) {
            const calls = new Map();
            const words = new Map();
            const waiting = new Map();
            const folder = ctx.location.directory;
            const tell = (event, data, more, onAnswer) =>
              send(folder, { hook_event_name: event, session_id: data.sessionID, ...more }, onAnswer);

            await ctx.tool.hook("execute.before", (event) => {
              const call = { tool_name: event.tool, tool_input: clip(event.input), tool_use_id: event.id, shortened: isLong(event.input) };
              calls.set(event.id, call);
              tell("PreToolUse", event, call);
            });

            const handlers = {
              "session.inbox.enqueued": (data) => {
                if (data.item?.type === "user") tell("UserPromptSubmit", data, { prompt: clip(data.item.payload?.text) });
              },
              "session.step.started": (data) => tell("SessionStart", data, { model: data.model?.id }),
              "session.tool.success": (data) => {
                const patch = data.metadata?.files?.map((file) => file.patch).join("\\n");
                tell("PostToolUse", data, { ...calls.get(data.id), tool_response: clip({ content: data.content, patch }) });
                calls.delete(data.id);
              },
              "session.tool.failed": (data) => {
                tell("PostToolUseFailure", data, { ...calls.get(data.id), error: data.error?.message ?? "Failed" });
                calls.delete(data.id);
              },
              "session.text.ended": (data) => words.set(data.sessionID, data.text),
              "session.execution.succeeded": (data) => {
                tell("Stop", data, { last_assistant_message: clip(words.get(data.sessionID)) });
                words.delete(data.sessionID);
              },
              "session.execution.failed": (data) => tell("StopFailure", data, { message: data.error?.message }),
              "session.execution.interrupted": (data) => tell("Interrupt", data),
              "session.deleted": (data) => tell("SessionEnd", data),
              "form.created": (data) => tell("Notification", data, { notification_type: "agent_needs_input", message: data.title ?? "Has a question for you" }),
              "permission.asked": (data) => {
                const call = calls.get(data.source?.id) ?? { tool_name: data.action, tool_input: { command: data.resources?.join(" ") } };
                const link = tell("PermissionRequest", data, { ...call, permission_suggestions: data.save ?? [] }, (answer) => {
                  const decision = { allow: "once", always: "always", deny: "reject" }[answer];
                  if (decision) ctx.permission.reply({ sessionID: data.sessionID, requestID: data.id, decision }).catch(() => {});
                });
                waiting.set(data.id, link);
              },
              // Answered in OpenCode itself, so Lilt stops asking.
              "permission.replied": (data) => {
                waiting.get(data.requestID)?.destroy();
                waiting.delete(data.requestID);
              },
            };

            const stop = new AbortController();
            void (async () => {
              for await (const event of ctx.event.subscribe({ signal: stop.signal })) {
                try {
                  if (!event.location || event.location.directory === folder) handlers[event.type]?.(event.data);
                } catch {}
              }
            })().catch(() => {});
            return () => {
              stop.abort();
              for (const link of waiting.values()) link.destroy();
            };
          },
        };

        """
    }
}
