import Foundation

/// User's response to a blocking coding-agent permission request.
public enum AgentApprovalDecision: String, Equatable, Sendable, Codable {
    case allow
    case always
    case deny
    /// Lets the agent fall back to its own terminal prompt without blocking or rejecting.
    case fallbackToTerminal
}

/// Normalized inbound event parsed from any supported coding agent's hook JSON.
public struct AgentHookEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case sessionStart
        case prompt
        case toolStart(tool: String, detail: String, toolUseID: String?, diff: DiffDelta?)
        case toolEnd(tool: String, detail: String, toolUseID: String?, failed: Bool, diff: DiffDelta?)
        case permissionRequest(tool: String, detail: String, suggestionsJSON: String?)
        case notification(title: String?, message: String)
        case stopped(message: String?)
        case error(message: String)
        case sessionEnd
    }

    public struct DiffDelta: Equatable, Sendable {
        public var added: Int
        public var removed: Int
        public var file: String?

        public init(added: Int, removed: Int, file: String?) {
            self.added = max(0, added)
            self.removed = max(0, removed)
            self.file = file
        }
    }

    public var agent: AgentKind
    public var sessionID: String
    public var cwd: String?
    public var terminal: TerminalTarget?
    public var kind: Kind

    public init(agent: AgentKind, sessionID: String, cwd: String? = nil, terminal: TerminalTarget? = nil, kind: Kind) {
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.terminal = terminal
        self.kind = kind
    }

    public var isBlocking: Bool {
        if case .permissionRequest = kind { return true }
        return false
    }
}

/// Parses native hook payloads from Claude Code, Gemini CLI, Antigravity, Copilot CLI, OpenCode,
/// Cursor, Codex, and custom scripts, and formats protocol-accurate approval responses.
public enum AgentHookProtocol {
    public static let maxPayloadBytes = 1_048_576

    /// Parses either a `lilt hook` envelope (`{"agent", "cwd", "bundle_id", "payload": {...}}`)
    /// or a raw tool hook JSON object directly.
    public static func parse(data: Data) -> AgentHookEvent? {
        guard !data.isEmpty, data.count <= maxPayloadBytes,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let envelopeAgent = string(root, "agent")
        let envelopeCwd = string(root, "cwd")
        let envelopeBundle = string(root, "bundle_id") ?? string(root, "bundleId")
        let envelopeTerm = string(root, "term_program") ?? string(root, "termProgram")

        let payload: [String: Any]
        if let nested = root["payload"] as? [String: Any] {
            payload = nested
        } else {
            payload = root
        }

        let rawEventName = string(payload, "hook_event_name")
            ?? string(payload, "hookEventName")
            ?? string(payload, "event")
            ?? string(payload, "type")
            ?? string(root, "event")
            ?? ""
        guard !rawEventName.isEmpty else { return nil }

        let inferredAgent = envelopeAgent
            ?? string(payload, "agent")
            ?? inferAgent(eventName: rawEventName, payload: payload)
        let agent = AgentKind(rawIdentifier: inferredAgent)

        let cwd = string(payload, "cwd") ?? string(payload, "workspace") ?? envelopeCwd
        let sessionID = string(payload, "session_id")
            ?? string(payload, "sessionId")
            ?? string(payload, "conversation_id")
            ?? fallbackSessionID(agent: agent, cwd: cwd)

        let terminal = TerminalTarget.resolve(
            bundleID: string(payload, "bundle_id") ?? envelopeBundle,
            termProgram: string(payload, "term_program") ?? envelopeTerm
        )

        guard let kind = parseKind(eventName: rawEventName, payload: payload) else { return nil }
        return AgentHookEvent(agent: agent, sessionID: sessionID, cwd: cwd, terminal: terminal, kind: kind)
    }

    /// Formats the response bytes written to `lilt hook` stdout for a blocking permission prompt.
    /// Empty data signals a non-interfering exit 0 fallback for protocols that support it (Claude Code).
    public static func encodeDecision(_ decision: AgentApprovalDecision, wireFormat: AgentWireFormat,
                                      suggestionsJSON: String? = nil) -> Data {
        switch wireFormat {
        case .claude:
            switch decision {
            case .fallbackToTerminal:
                return Data()
            case .allow:
                return encodeJSON([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": ["behavior": "allow"],
                    ],
                ])
            case .always:
                var inner: [String: Any] = ["behavior": "allow"]
                if let suggestionsJSON,
                   let data = suggestionsJSON.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) {
                    inner["updatedPermissions"] = parsed
                }
                return encodeJSON([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": inner,
                    ],
                ])
            case .deny:
                return encodeJSON([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": [
                            "behavior": "deny",
                            "message": "Denied from Lilt",
                        ],
                    ],
                ])
            }

        case .copilot:
            switch decision {
            case .allow, .always:
                return encodeJSON(["permissionDecision": "allow"])
            case .deny:
                return encodeJSON([
                    "permissionDecision": "deny",
                    "permissionDecisionReason": "Denied from Lilt",
                ])
            case .fallbackToTerminal:
                return encodeJSON(["permissionDecision": "ask"])
            }

        case .gemini, .antigravity:
            switch decision {
            case .allow, .always:
                return encodeJSON(["decision": "allow"])
            case .deny:
                return encodeJSON(["decision": "deny", "reason": "Denied from Lilt"])
            case .fallbackToTerminal:
                return encodeJSON(["decision": "ask"])
            }

        case .opencode, .generic:
            let word: String = switch decision {
            case .allow: "allow"
            case .always: "always"
            case .deny: "deny"
            case .fallbackToTerminal: "ask"
            }
            return encodeJSON(["decision": word])
        }
    }

    /// Safe fallback response printed by `lilt hook` when Lilt is closed or unreachable.
    /// Ensures fail-closed agents fall back cleanly to their own terminal prompt.
    public static func offlineFallback(for agent: AgentKind, payloadData: Data) -> Data {
        guard let event = parse(data: payloadData), event.isBlocking else { return Data() }
        return encodeDecision(.fallbackToTerminal, wireFormat: agent.wireFormat)
    }

    // MARK: - Event Normalization

    private static func parseKind(eventName: String, payload: [String: Any]) -> AgentHookEvent.Kind? {
        let key = eventName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ".", with: "")
            .lowercased()

        let tool = string(payload, "tool_name") ?? string(payload, "toolName") ?? string(payload, "tool") ?? "Tool"
        let input = (payload["tool_input"] as? [String: Any])
            ?? (payload["toolInput"] as? [String: Any])
            ?? (payload["input"] as? [String: Any])
            ?? (payload["arguments"] as? [String: Any])
            ?? [:]
        let toolUseID = string(payload, "tool_use_id") ?? string(payload, "toolUseId") ?? string(payload, "call_id")
        let detail = summarizeTool(tool: tool, input: input, payload: payload)

        switch key {
        case "sessionstart", "sessioncreated":
            return .sessionStart

        case "userpromptsubmit", "userpromptsubmitted", "beforeagent", "preinvocation", "prompt", "thinking":
            return .prompt

        case "pretooluse", "beforetool", "toolexecutebefore", "toolstart", "subagentstart":
            let diff = extractDiff(tool: tool, input: input)
            return .toolStart(tool: tool, detail: detail, toolUseID: toolUseID, diff: diff)

        case "posttooluse", "aftertool", "postinvocation", "toolexecuteafter", "toolend", "subagentstop":
            let diff = extractDiff(tool: tool, input: input)
            let failed = bool(payload, "is_error") || bool(payload, "failed") || string(payload, "error") != nil
            return .toolEnd(tool: tool, detail: detail, toolUseID: toolUseID, failed: failed, diff: diff)

        case "posttoolusefailure", "toolfailed", "toolerror":
            return .toolEnd(tool: tool, detail: detail, toolUseID: toolUseID, failed: true, diff: nil)

        case "permissionrequest", "permissionasked", "approval", "approvalrequest":
            let suggestions = rawJSONString(payload["permission_suggestions"] ?? payload["permissionSuggestions"])
            return .permissionRequest(tool: tool, detail: detail, suggestionsJSON: suggestions)

        case "notification":
            let message = string(payload, "message") ?? string(payload, "body") ?? string(payload, "title") ?? "Needs attention"
            let title = string(payload, "title")
            let notificationType = string(payload, "notification_type")?.lowercased() ?? ""
            if notificationType == "permission_prompt" {
                return .permissionRequest(tool: tool, detail: message, suggestionsJSON: nil)
            }
            return .notification(title: title, message: message)

        case "stop", "afteragent", "agentstop", "sessionidle", "done", "finished", "complete":
            let message = string(payload, "last_assistant_message") ?? string(payload, "message") ?? string(payload, "summary")
            return .stopped(message: message.map(cleanSingleLine))

        case "stopfailure", "sessionerror", "error", "failed":
            let message = string(payload, "error") ?? string(payload, "message") ?? "Agent stopped with an error"
            return .error(message: cleanSingleLine(message))

        case "sessionend", "sessiondeleted", "exit":
            return .sessionEnd

        default:
            return nil
        }
    }

    private static func inferAgent(eventName: String, payload: [String: Any]) -> String {
        if eventName.contains(".") { return "opencode" }
        if ["BeforeAgent", "BeforeTool", "AfterTool", "AfterAgent"].contains(eventName) { return "gemini" }
        if ["PreInvocation", "PostInvocation"].contains(eventName) { return "antigravity" }
        if ["sessionStart", "userPromptSubmitted", "agentStop"].contains(eventName) { return "copilot" }
        if string(payload, "transcript_path")?.contains(".claude") == true { return "claude" }
        return "claude"
    }

    private static func fallbackSessionID(agent: AgentKind, cwd: String?) -> String {
        let base = cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "default"
        return "\(agent.rawIdentifier)-\(base)"
    }

    // MARK: - Tool Summary & Live Diff Counting

    static func summarizeTool(tool: String, input: [String: Any], payload: [String: Any]) -> String {
        let direct = string(input, "command")
            ?? string(input, "CommandLine")
            ?? string(input, "cmd")
            ?? string(input, "file_path")
            ?? string(input, "filePath")
            ?? string(input, "TargetFile")
            ?? string(input, "AbsolutePath")
            ?? string(input, "path")
            ?? string(input, "pattern")
            ?? string(input, "query")
            ?? string(input, "url")
            ?? string(input, "description")
            ?? string(payload, "message")
        guard let direct, !direct.isEmpty else { return tool }
        let cleaned = cleanSingleLine(direct)
        if cleaned.hasPrefix("/") {
            return URL(fileURLWithPath: cleaned).lastPathComponent
        }
        return cleaned
    }

    /// Extracts added/removed line counts and target filename from edit/write/patch tool inputs.
    public static func extractDiff(tool: String, input: [String: Any]) -> AgentHookEvent.DiffDelta? {
        let lowerTool = tool.lowercased()
        let file = string(input, "file_path")
            ?? string(input, "filePath")
            ?? string(input, "TargetFile")
            ?? string(input, "path")

        // Single string replacement (Claude Edit, Cursor, Antigravity replace_file_content).
        if let oldStr = string(input, "old_string") ?? string(input, "oldString") ?? string(input, "TargetContent"),
           let newStr = string(input, "new_string") ?? string(input, "newString") ?? string(input, "ReplacementContent") {
            let (added, removed) = lineDelta(old: oldStr, new: newStr)
            return AgentHookEvent.DiffDelta(added: added, removed: removed, file: file)
        }

        // MultiEdit / multi_replace_file_content array of edits.
        if let edits = (input["edits"] as? [[String: Any]]) ?? (input["ReplacementChunks"] as? [[String: Any]]) {
            var added = 0
            var removed = 0
            for edit in edits {
                let oldStr = string(edit, "old_string") ?? string(edit, "oldString") ?? string(edit, "TargetContent") ?? ""
                let newStr = string(edit, "new_string") ?? string(edit, "newString") ?? string(edit, "ReplacementContent") ?? ""
                let delta = lineDelta(old: oldStr, new: newStr)
                added += delta.added
                removed += delta.removed
            }
            if added > 0 || removed > 0 {
                return AgentHookEvent.DiffDelta(added: added, removed: removed, file: file)
            }
        }

        // Unified patch text (Codex apply_patch, git patches).
        if let patch = string(input, "patch") ?? string(input, "diff") {
            var added = 0
            var removed = 0
            for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.hasPrefix("+"), !line.hasPrefix("+++") { added += 1 }
                else if line.hasPrefix("-"), !line.hasPrefix("---") { removed += 1 }
            }
            if added > 0 || removed > 0 {
                return AgentHookEvent.DiffDelta(added: added, removed: removed, file: file)
            }
        }

        // Full file write (Claude Write, write_to_file).
        if lowerTool.contains("write") || lowerTool.contains("create"),
           let content = string(input, "content") ?? string(input, "CodeContent") {
            let lines = content.isEmpty ? 0 : content.split(separator: "\n", omittingEmptySubsequences: false).count
            if lines > 0 {
                return AgentHookEvent.DiffDelta(added: lines, removed: 0, file: file)
            }
        }

        return nil
    }

    private static func lineDelta(old: String, new: String) -> (added: Int, removed: Int) {
        let oldLines = old.isEmpty ? [] : old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = new.isEmpty ? [] : new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var oldCounts: [String: Int] = [:]
        for line in oldLines { oldCounts[line, default: 0] += 1 }
        var shared = 0
        for line in newLines {
            if let remaining = oldCounts[line], remaining > 0 {
                oldCounts[line] = remaining - 1
                shared += 1
            }
        }
        return (max(0, newLines.count - shared), max(0, oldLines.count - shared))
    }

    private static func cleanSingleLine(_ text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= 120 { return collapsed }
        return String(collapsed.prefix(117)) + "…"
    }

    private static func string(_ dict: [String: Any], _ key: String) -> String? {
        guard let value = dict[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func bool(_ dict: [String: Any], _ key: String) -> Bool {
        dict[key] as? Bool ?? false
    }

    private static func rawJSONString(_ value: Any?) -> String? {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func encodeJSON(_ object: [String: Any]) -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return Data() }
        var result = data
        result.append(0x0A)
        return result
    }
}
