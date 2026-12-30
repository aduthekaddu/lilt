import Darwin
import Foundation

/// Agents that support one-click idempotent hook installation from Lilt Settings or `lilt agent install`.
public enum AgentHookTarget: String, CaseIterable, Sendable, Identifiable {
    case claude
    case gemini
    case antigravity
    case copilot
    case opencode

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .gemini: "Gemini CLI"
        case .antigravity: "Antigravity"
        case .copilot: "Copilot CLI"
        case .opencode: "OpenCode"
        }
    }

    public var cliAlias: String {
        switch self {
        case .claude: "claude"
        case .gemini: "gemini"
        case .antigravity: "agy"
        case .copilot: "copilot"
        case .opencode: "opencode"
        }
    }

    public var agentKind: AgentKind {
        switch self {
        case .claude: .claude
        case .gemini: .gemini
        case .antigravity: .antigravity
        case .copilot: .copilot
        case .opencode: .opencode
        }
    }

    public init?(argument: String) {
        switch argument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "claude", "claude-code": self = .claude
        case "gemini", "gemini-cli": self = .gemini
        case "agy", "antigravity": self = .antigravity
        case "copilot", "copilot-cli": self = .copilot
        case "opencode", "open-code": self = .opencode
        default: return nil
        }
    }

    /// Relative path under the user's home directory where this agent's hook config lives.
    public var relativeConfigPath: String {
        switch self {
        case .claude: ".claude/settings.json"
        case .gemini: ".gemini/settings.json"
        case .antigravity: ".gemini/config/hooks.json"
        case .copilot: ".copilot/hooks/lilt.json"
        case .opencode: ".config/opencode/plugins/lilt.js"
        }
    }

    public func configURL(home: URL) -> URL {
        home.appendingPathComponent(relativeConfigPath)
    }
}

/// Idempotent installer and uninstaller for coding-agent hook configs. Preserves unrelated
/// user hooks and keys intact, and writes files atomically.
public enum AgentHookInstaller {
    private static let marker = "lilt hook"
    private static let openCodeMarker = "// Managed by Lilt"

    public enum InstallError: Error, LocalizedError, Equatable {
        case unreadableConfig(String)
        case invalidJSON(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .unreadableConfig(let path): "Could not read \(path)."
            case .invalidJSON(let path): "\(path) is not valid JSON."
            case .writeFailed(let reason): reason
            }
        }
    }

    /// Default socket path shared between Lilt.app and `lilt hook`.
    /// Falls back to `/tmp/lilt-<uid>.sock` when a long home path would exceed Darwin's 104-byte `sun_path` limit.
    public static func socketPath(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        if let env = ProcessInfo.processInfo.environment["LILT_SOCKET"], !env.isEmpty {
            return env
        }
        let preferred = home.appendingPathComponent("Library/Application Support/Lilt/lilt.sock").path
        if preferred.utf8.count <= 100 {
            return preferred
        }
        return "/tmp/lilt-\(getuid()).sock"
    }

    /// Resolves the executable path to invoke from hooks: prefers the app's bundled helper when
    /// running inside Lilt.app, otherwise falls back to common install locations or `lilt`.
    public static func resolvedCLIPath(bundleURL: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let fm = FileManager.default
        if let bundleURL {
            let helper = bundleURL.appendingPathComponent("Contents/Helpers/lilt").path
            if fm.isExecutableFile(atPath: helper) { return helper }
        }
        let candidates = [
            "/Applications/Lilt.app/Contents/Helpers/lilt",
            home.appendingPathComponent(".local/bin/lilt").path,
            "/opt/homebrew/bin/lilt",
            "/usr/local/bin/lilt",
        ]
        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return "lilt"
    }

    public static func isInstalled(_ target: AgentHookTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let url = target.configURL(home: home)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        switch target {
        case .opencode:
            return text.contains(openCodeMarker) || text.contains(marker)
        case .claude, .gemini, .antigravity, .copilot:
            return text.contains(marker)
        }
    }

    public static func install(_ target: AgentHookTarget, cliPath: String,
                               home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let url = target.configURL(home: home)
        let command = "\(shellQuoted(cliPath)) hook --agent \(target.cliAlias)"
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw InstallError.writeFailed("Could not create \(url.deletingLastPathComponent().path): \(error.localizedDescription)")
        }

        switch target {
        case .claude:
            let events = [
                "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                "PermissionRequest", "Notification", "Stop", "StopFailure", "SessionEnd",
            ]
            try mergeNestedHooksJSON(at: url, events: events, command: command, timeout: 600, matcher: "*")

        case .gemini:
            let events = ["SessionStart", "BeforeAgent", "BeforeTool", "AfterTool", "AfterAgent", "Notification", "SessionEnd"]
            try mergeNestedHooksJSON(at: url, events: events, command: command, timeout: 60000, matcher: "*")

        case .antigravity:
            let events = ["PreInvocation", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop"]
            try mergeFlatHooksJSON(at: url, events: events, command: command, timeout: 600)

        case .copilot:
            let events = [
                "sessionStart", "userPromptSubmitted", "preToolUse", "permissionRequest",
                "postToolUse", "agentStop", "sessionEnd", "notification",
            ]
            var hooksMap: [String: Any] = [:]
            for event in events {
                hooksMap[event] = [[
                    "type": "command",
                    "bash": command,
                    "timeoutSec": event == "permissionRequest" ? 600 : 10,
                ]]
            }
            let payload: [String: Any] = ["version": 1, "hooks": hooksMap]
            try writeJSON(payload, to: url)

        case .opencode:
            let script = openCodePluginScript(cliPath: cliPath)
            do {
                try Data(script.utf8).write(to: url, options: .atomic)
            } catch {
                throw InstallError.writeFailed("Could not write \(url.path): \(error.localizedDescription)")
            }
        }
    }

    public static func uninstall(_ target: AgentHookTarget,
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let url = target.configURL(home: home)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }

        switch target {
        case .copilot, .opencode:
            do {
                try fm.removeItem(at: url)
            } catch {
                throw InstallError.writeFailed("Could not remove \(url.path): \(error.localizedDescription)")
            }

        case .claude, .gemini:
            var root = try readJSONObject(at: url)
            guard var hooks = root["hooks"] as? [String: Any] else { return }
            for (event, rawValue) in hooks {
                guard var groups = rawValue as? [[String: Any]] else { continue }
                groups = groups.compactMap { group in
                    guard var entries = group["hooks"] as? [[String: Any]] else { return group }
                    entries.removeAll { isLiltEntry($0) }
                    if entries.isEmpty { return nil }
                    var updated = group
                    updated["hooks"] = entries
                    return updated
                }
                if groups.isEmpty { hooks.removeValue(forKey: event) }
                else { hooks[event] = groups }
            }
            if hooks.isEmpty { root.removeValue(forKey: "hooks") }
            else { root["hooks"] = hooks }
            try writeJSON(root, to: url)

        case .antigravity:
            var root = try readJSONObject(at: url)
            for (event, rawValue) in root {
                guard var entries = rawValue as? [[String: Any]] else { continue }
                entries.removeAll { isLiltEntry($0) }
                if entries.isEmpty { root.removeValue(forKey: event) }
                else { root[event] = entries }
            }
            try writeJSON(root, to: url)
        }
    }

    // MARK: - JSON Merge Helpers

    private static func mergeNestedHooksJSON(at url: URL, events: [String], command: String, timeout: Int, matcher: String) throws {
        var root = FileManager.default.fileExists(atPath: url.path) ? try readJSONObject(at: url) : [:]
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        for event in events {
            var groups = (hooks[event] as? [[String: Any]]) ?? []
            // Remove any earlier Lilt entry first so reinstall updates the CLI path cleanly.
            groups = groups.compactMap { group in
                guard var entries = group["hooks"] as? [[String: Any]] else { return group }
                entries.removeAll { isLiltEntry($0) }
                if entries.isEmpty { return nil }
                var updated = group
                updated["hooks"] = entries
                return updated
            }
            let entryTimeout = event == "PermissionRequest" ? timeout : min(timeout, 10)
            let hookEntry: [String: Any] = [
                "type": "command",
                "command": command,
                "timeout": entryTimeout,
            ]
            groups.append([
                "matcher": matcher,
                "hooks": [hookEntry],
            ])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        try writeJSON(root, to: url)
    }

    private static func mergeFlatHooksJSON(at url: URL, events: [String], command: String, timeout: Int) throws {
        var root = FileManager.default.fileExists(atPath: url.path) ? try readJSONObject(at: url) : [:]
        for event in events {
            var entries = (root[event] as? [[String: Any]]) ?? []
            entries.removeAll { isLiltEntry($0) }
            entries.append([
                "type": "command",
                "command": command,
                "timeout": event == "PermissionRequest" ? timeout : 10,
            ])
            root[event] = entries
        }
        try writeJSON(root, to: url)
    }

    private static func isLiltEntry(_ entry: [String: Any]) -> Bool {
        let cmd = (entry["command"] as? String) ?? (entry["bash"] as? String) ?? ""
        return cmd.contains(marker)
    }

    private static func readJSONObject(at url: URL) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: url) else {
            throw InstallError.unreadableConfig(url.path)
        }
        if data.isEmpty { return [:] }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw InstallError.invalidJSON(url.path)
        }
        return object
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        do {
            var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            data.append(0x0A)
            try data.write(to: url, options: .atomic)
        } catch {
            throw InstallError.writeFailed("Could not write \(url.path): \(error.localizedDescription)")
        }
    }

    private static func shellQuoted(_ path: String) -> String {
        guard path.contains(where: { $0.isWhitespace || $0 == "'" || $0 == "\"" }) else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func openCodePluginScript(cliPath: String) -> String {
        let escaped = cliPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        \(openCodeMarker): forwards OpenCode session events to Lilt.
        import { spawnSync } from "node:child_process";

        const LILT_BIN = "\(escaped)";

        function sendToLilt(eventName, payload) {
          try {
            const body = JSON.stringify({ event: eventName, ...(payload || {}) });
            const res = spawnSync(LILT_BIN, ["hook", "--agent", "opencode"], {
              input: body,
              encoding: "utf8",
              timeout: eventName === "permission.asked" ? 600000 : 3000,
            });
            return res.stdout ? JSON.parse(res.stdout) : null;
          } catch {
            return null;
          }
        }

        export const LiltPlugin = async ({ directory }) => ({
          event: async ({ event }) => {
            if (!event?.type) return;
            const watched = new Set([
              "session.created", "session.idle", "session.error", "session.deleted",
              "tool.execute.before", "tool.execute.after", "permission.asked",
            ]);
            if (!watched.has(event.type)) return;
            sendToLilt(event.type, { cwd: directory, ...(event.properties || {}) });
          },
        });
        """
    }
}
