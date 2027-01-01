import Foundation

/// One thing that happened in one session, whichever agent reported it.
public struct AgentHookEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case started
        case prompt(String?)
        case toolStarted(AgentToolCall)
        case toolEnded(AgentToolCall, failed: Bool)
        /// How many more agents work for this one: 1 or -1.
        case helpers(Int)
        /// The agent waits for an answer on this connection.
        case asked(AgentRequest.Subject, allow: AgentRequest.Allow)
        /// The agent waits for something only its own window can give.
        case calling(String)
        case finished(String?)
        case failed(String)
        /// The user stopped the turn.
        case interrupted
        case vitals(context: Double?, limits: AgentLimits?)
        case ended
        /// The turn is over, and this connection waits for words that start the next one.
        case listens
    }

    public var key: AgentSessionKey
    public var folder: String?
    public var place: AgentPlace?
    public var model: String?
    /// The agent's own process.
    public var process: Int32?
    /// What the agent said at the end of its turn, word for word. Nil when it did not come whole.
    public var answer: String?
    /// The file the agent writes its session to.
    public var transcript: String?
    public var tasks: AgentTaskChange?
    /// An agent working for the session did this, not the session itself.
    public var isHelper = false
    /// Claude tells that a prompt is still open. A request may have told about it before.
    public var isReminder = false
    /// The agent reads what its hook writes at this moment, so words the user typed for it can go along.
    public var canCarryWords = false
    public var kind: Kind

    public init(key: AgentSessionKey, folder: String? = nil, place: AgentPlace? = nil, model: String? = nil, process: Int32? = nil,
                transcript: String? = nil, tasks: AgentTaskChange? = nil, isHelper: Bool = false, kind: Kind) {
        self.key = key
        self.folder = folder
        self.place = place
        self.model = model
        self.process = process
        self.transcript = transcript
        self.tasks = tasks
        self.isHelper = isHelper
        self.kind = kind
    }

    /// The agent, or the hook that listens for it, waits until the user did something.
    public var isBlocking: Bool {
        switch kind {
        case .asked, .listens: true
        default: false
        }
    }
}

/// Reads what the agents' hooks report, and writes the answers the way each agent reads them.
public enum AgentHookProtocol {
    /// The most one message may hold. `lilt hook` shortens longer ones.
    public static let maximumBytes = 4_194_304
    /// The most bytes of text a request can have on the island.
    static let maximumRequest = 60_000

    /// Reads what `lilt hook` sends: `{"agent", "cwd", "place", "pid", "payload"}`, or a payload alone.
    public static func parse(data: Data, now: Date = Date()) -> AgentHookEvent? {
        guard !data.isEmpty, data.count <= maximumBytes, let root = AgentFields(data) else { return nil }
        let payload = root.object("payload") ?? root
        guard let name = payload.string("hook_event_name", "hookEventName", "event", "type") ?? root.string("event") else { return nil }
        let agent = AgentKind(rawIdentifier: root.string("agent") ?? payload.string("agent") ?? "claude")
        let folder = payload.string("cwd") ?? payload.strings("workspacePaths").first ?? payload.strings("workspace_roots").first ?? root.string("cwd")
        let id = payload.id("session_id", "sessionId", "sessionID", "conversation_id", "conversationId")
        let process = root.number("pid").flatMap { Int32(exactly: $0) }.flatMap { $0 > 1 ? $0 : nil }
        let key = AgentSessionKey(agent: agent, session: id, process: process, folder: folder)
        guard var kind = kind(of: name, payload, agent: agent, folder: folder, now: now) else { return nil }
        if root.flag("listens") {
            guard case .finished = kind, key.hearsWords else { return nil }
            kind = .listens
        }
        // Allow covers all of a request, so one that did not come whole, or that nobody would read here, is asked in the agent's own window.
        if case .asked(let subject, _) = kind, root.flag("shortened") || payload.flag("shortened") || subject.length > maximumRequest {
            kind = .calling("Asks for something too long to show here")
        }

        var event = AgentHookEvent(key: key, folder: folder, kind: kind)
        event.place = root.object("place").flatMap(AgentPlace.init)
        event.model = model(payload)
        event.process = process
        // OpenCode's plugin cuts a text at this length without a word about it.
        if case .finished = kind, !root.flag("shortened"), !payload.flag("shortened"), let words = lastWords(payload), words.utf16.count < 60_000 { event.answer = words }
        event.transcript = payload.string("transcript_path", "transcriptPath")
        event.isHelper = payload.string("agent_id") != nil
        event.isReminder = payload.string("notification_type") == "permission_prompt"
        // What a helper hears stays with the helper.
        event.canCarryWords = !event.isHelper && key.hearsWords && carriers[name] != nil && kind != .listens
        switch kind {
        case .toolStarted(let call), .toolEnded(let call, failed: false): event.tasks = tasks(payload, tool: call.name)
        default: break
        }
        return event
    }

    /// The hooks whose output the agent reads, and what it does with it.
    private enum Carrier { case beside, instead }
    private static let carriers: [String: Carrier] = ["PostToolUse": .beside, "PostToolUseFailure": .beside, "Stop": .instead]

    /// Whether this Claude can be woken by a hook that stays after its turn. An older one would wait for it with its prompt.
    /// `background_tasks` came to the same message later than the way to wake it.
    public static func canBeWoken(_ payload: Data) -> Bool { AgentFields(payload)?.raw["background_tasks"] != nil }

    /// The message `lilt hook` sends: the agent's own words, and where it runs.
    /// - Parameter listens: The hook stays until there are words for the agent.
    public static func message(agent: AgentKind, payload data: Data, folder: String, place: [String: String], process: Int32?, listens: Bool = false) -> Data? {
        guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var root: [String: Any] = ["agent": agent.rawIdentifier, "cwd": folder, "payload": payload]
        if !place.isEmpty { root["place"] = place }
        if let process { root["pid"] = process }
        if listens { root["listens"] = true }
        // The output of one command can be larger than Lilt takes. The island shows a few lines of it.
        if data.count > maximumBytes / 2 {
            root["payload"] = shortened(payload)
            root["shortened"] = true
        }
        guard let message = try? JSONSerialization.data(withJSONObject: root), message.count < maximumBytes else { return nil }
        return message + Data("\n".utf8)
    }

    private static func shortened(_ value: Any) -> Any {
        switch value {
        case let text as String: text.utf8.count > 40_000 ? String(text.prefix(4000)) + "\n" + String(text.suffix(4000)) : text
        case let list as [Any]: list.prefix(200).map(shortened)
        case let object as [String: Any]: object.mapValues(shortened)
        default: value
        }
    }

    // MARK: - What happened

    private static func kind(of name: String, _ payload: AgentFields, agent: AgentKind, folder: String?, now: Date) -> AgentHookEvent.Kind? {
        switch name.lowercased().filter(\.isLetter) {
        case "sessionstart": return .started
        case "userpromptsubmit", "userpromptsubmitted", "beforeagent", "beforesubmitprompt", "prompt", "thinking":
            return .prompt(payload.string("prompt", "user_prompt").map { AgentText.prose($0) })
        case "preinvocation":
            // Antigravity reports every call of its model. Only the first one of a turn is new work.
            return payload.number("invocationNum") ?? 0 == 0 ? .prompt(payload.string("lastUserInput").map { AgentText.prose($0) }) : nil

        case "pretooluse", "beforetool", "toolstart": return .toolStarted(toolCall(payload, folder: folder))
        case "posttooluse", "aftertool", "toolend":
            let call = toolCall(payload, folder: folder)
            let failed = payload.flag("is_error", "failed") || payload.string("error") != nil
                || payload.object("tool_response", "tool_result")?.string("error") != nil
                || payload.object("tool_result")?.string("result_type") == "failure"
                || call.work == .run && payload.string("result").map { report($0).failed } == true
            return .toolEnded(ended(call, payload, failed: failed, folder: folder), failed: failed)
        case "posttoolusefailure", "toolfailed", "toolerror":
            return payload.flag("is_interrupt") ? .interrupted : .toolEnded(ended(toolCall(payload, folder: folder), payload, failed: true, folder: folder), failed: true)

        case "subagentstart": return .helpers(1)
        case "subagentstop": return .helpers(-1)

        case "permissionrequest", "approvalrequest", "approval":
            // The same lines in both texts count twice, even when the change shows them only once.
            if let input = toolInput(payload) {
                guard let data = try? JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
                      data.count <= maximumRequest else { return .calling("Asks for something too long to show here") }
            }
            return asked(payload, call: toolCall(payload, folder: folder, context: nil), agent: agent, folder: folder)
        case "notification": return notification(payload, agent: agent)

        case "stop", "afteragent", "agentstop", "done", "finished", "complete":
            switch payload.string("status") {
            case "error": return .failed("It ended with an error.")
            case "aborted": return .interrupted
            default: break
            }
            if let error = payload.string("error") { return .failed(AgentText.prose(error)) }
            switch payload.string("terminationReason") {
            case "USER_CANCELED": return .interrupted
            case "ERROR": return .failed("It ended with an error.")
            case "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED": return .failed("It reached its limit for one turn.")
            default: break
            }
            return .finished(lastWords(payload).map { AgentText.prose($0) })
        case "stopfailure", "error", "failed": return .failed(failure(payload))
        case "interrupt", "interrupted": return .interrupted
        case "sessionend", "exit": return .ended

        case "status", "statusline":
            return .vitals(context: payload.object("context_window")?.number("used_percentage").map { min(1, max(0, $0 / 100)) },
                           limits: payload.object("rate_limits").flatMap { AgentLimits.claude($0.raw, now: now) })
        default: return nil
        }
    }

    private static func asked(_ payload: AgentFields, call: AgentToolCall, agent: AgentKind, folder: String?) -> AgentHookEvent.Kind {
        // Only Claude's own two tools take an answer. A press on any other tool lets it run, so the island shows what runs.
        if agent == .claude, let input = payload.object("tool_input") {
            if call.isQuestion {
                guard let questions = questions(input) else { return .calling("Has a question") }
                return .asked(.questions(questions, picks: questions.map { _ in [] }, position: 0), allow: .once)
            }
            if call.isPlan, let plan = input.string("plan") {
                return .asked(.plan(self.plan(plan, input)), allow: .once)
            }
        }
        var warning: String?
        if case .command(let command) = call.stage {
            warning = AgentCommandWarning.text(for: command.text)
        } else if call.work == .edit, let folder, changedFiles(payload).contains(where: { AgentText.outside($0, folder) != nil }) {
            warning = "Outside the project's folder"
        }
        var call = whole(call, payload, folder: folder)
        if agent == .claude, onlyItsWindowCanAllow(payload) {
            call.details.append("Only Claude's own window can allow this.")
            return .asked(.permission(call, warning: warning), allow: .inItsWindow)
        }
        let suggestions = payload.raw["permission_suggestions"] as? [Any] ?? []
        // Beside a warning there is no Always.
        if !suggestions.isEmpty, warning == nil { call.details += lines(of: suggestions.map(rule).joined(separator: ", "), after: "Always covers: ") }
        return .asked(.permission(call, warning: warning), allow: suggestions.isEmpty ? .once : .always)
    }

    /// An MCP server can mark a tool with `anthropic/requiresUserInteraction`. Claude then ignores a hook that allows the call, keeps its own prompt, and still takes a hook that denies the call.
    /// The payload does not carry the mark. It shows in the rules Claude suggests to save: the list is there and empty.
    /// An unmarked MCP tool has a rule in the list, or no list (an ask rule, a hook that asks, plan mode), and a hook can allow the call.
    private static func onlyItsWindowCanAllow(_ payload: AgentFields) -> Bool {
        payload.object("mcp_server") != nil && (payload.raw["permission_suggestions"] as? [Any])?.isEmpty == true
    }

    /// The agent's plan, and what else a press on Start lets it do.
    private static func plan(_ text: String, _ input: AgentFields) -> String {
        let more = input.raw.keys.sorted().filter { $0 != "plan" && $0 != "planFilePath" }.flatMap { key in
            let prompts = (input.list("allowedPrompts") ?? []).map { $0.string("prompt") }
            guard key == "allowedPrompts", !prompts.isEmpty, !prompts.contains(nil) else { return lines(of: input.raw[key]!, after: key + ": ") }
            return lines(of: prompts.compactMap { $0 }.joined(separator: ", "), after: "Start also allows: ")
        }
        return ([AgentText.prose(AgentText.visible(text), limit: nil)] + more).joined(separator: "\n")
    }

    /// What one suggestion of the agent lets it do from now on.
    private static func rule(_ suggestion: Any) -> String {
        if let pattern = suggestion as? String { return pattern }
        let fields = (suggestion as? [String: Any]).map(AgentFields.init) ?? AgentFields([:])
        switch fields.string("type") {
        case "addRules" where fields.string("behavior") == "allow":
            let rules = (fields.list("rules") ?? []).compactMap { rule -> String? in
                guard let tool = rule.string("toolName") else { return nil }
                guard let content = rule.string("ruleContent") else { return toolName(tool) }
                return tool == "Bash" ? content : toolName(tool) + " " + content
            }
            if !rules.isEmpty { return rules.joined(separator: ", ") }
        case "setMode" where fields.string("mode") == "acceptEdits": return "every edit in this session"
        case "addDirectories":
            if let folders = fields.raw["directories"] as? [String], !folders.isEmpty { return "files in " + folders.joined(separator: ", ") }
        default: break
        }
        return lines(of: suggestion).joined(separator: " ")
    }

    /// The call with all that a press on Allow lets it do, so nothing of it is out of sight.
    private static func whole(_ call: AgentToolCall, _ payload: AgentFields, folder: String?) -> AgentToolCall {
        var call = call
        call.name = AgentText.visible(call.name)
        call.subject = AgentText.visible(call.subject)
        let given = toolInput(payload)
        guard let input = given as? [String: Any] else {
            call.details = given.map { lines(of: $0) } ?? []
            return call
        }
        let fields = AgentFields(input)
        // What the stage shows, and the agent's own words about it.
        var shown: Set<String> = []
        func isShown(_ keys: [String]) { if let key = keys.first(where: { fields.text($0) != nil }) { shown.insert(key) } }
        switch call.stage {
        case .command(let command):
            call.stage = .command(AgentCommand(AgentText.visible(command.text)))
            shown.formUnion(commandKeys.first { fields.string($0) != nil }.map { [$0] } ?? [])
            shown.formUnion(["description", "timeout"])
            if let place = fields.string("workdir"), place == folder { shown.insert("workdir") }
        case .diff(var diff):
            if let text = patchText(fields) {
                // Every file of it, and not only the first.
                diff.lines = text.components(separatedBy: "\n").map { line in
                    AgentDiffLine(line.hasPrefix("+") ? .added : line.hasPrefix("-") ? .removed : .context, line)
                }
                shown.formUnion(input.keys.filter { fields.raw[$0] as? String == text })
            } else {
                // `diff` reads one of these three forms.
                shown.formUnion(pathKeys.first { fields.string($0) != nil }.map { [$0] } ?? [])
                if newTextKeys.contains(where: { fields.text($0) != nil }) {
                    isShown(oldTextKeys)
                    isShown(newTextKeys)
                } else if let edits = fields.list("edits", "ReplacementChunks"), !edits.isEmpty {
                    // One old text and one new one each, and nothing else.
                    func isPlain(_ edit: AgentFields) -> Bool {
                        let old = oldTextKeys.count { edit.text($0) != nil }, new = newTextKeys.count { edit.text($0) != nil }
                        return new == 1 && old <= 1 && edit.raw.count == old + new
                    }
                    if edits.allSatisfy(isPlain) { shown.insert(fields.raw["edits"] is [[String: Any]] ? "edits" : "ReplacementChunks") }
                } else {
                    isShown(contentKeys)
                }
            }
            // A file that a link leads to is named with the place it really has.
            let given = AgentText.path(diff.path, in: folder)
            let place = given.hasPrefix("/") || given.hasPrefix("~") ? nil : folder.flatMap { AgentText.outside(diff.path, $0) }
            diff.path = AgentText.visible(place.map { given + " → " + $0 } ?? given)
            diff.lines = diff.lines.map { AgentDiffLine($0.kind, AgentText.visible($0.text), number: $0.number) }
            call.stage = .diff(diff)
        default: break
        }
        call.details = input.keys.sorted().filter { !shown.contains($0) }.flatMap { key in lines(of: input[key]!, after: key + ": ") }
        if call.diff?.lines.isEmpty == true {
            call.details.insert(shown.isDisjoint(with: contentKeys) ? "Changes no line" : "Leaves the file empty", at: 0)
        }
        return call
    }

    private static func lines(of value: Any, after name: String = "") -> [String] {
        let text = value as? String ?? (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
        return AgentText.visible(name + text).components(separatedBy: "\n")
    }

    /// The most answers a question can have on the island, where each has a row of its own.
    static let maximumOptions = 4

    /// Nil when the island cannot ask all of it. The agent then asks in its own window.
    static func questions(_ input: AgentFields) -> [AgentQuestion]? {
        guard let asked = input.list("questions"), !asked.isEmpty else { return nil }
        let questions = asked.compactMap { question -> AgentQuestion? in
            let options = (question.list("options") ?? []).compactMap { option in
                option.string("label").map { AgentQuestion.Option(AgentText.visible($0), detail: option.string("description").map { AgentText.line(AgentText.visible($0)) } ?? "", answer: $0) }
            }
            guard let text = question.string("question"), (1...maximumOptions).contains(options.count), options.count == question.list("options")?.count else { return nil }
            let whole = AgentQuestion(text: AgentText.visible(text), header: question.string("header") ?? "", options: options, allowsSeveral: question.flag("multiSelect"))
            return whole.rows <= AgentPeek.mostQuestionRows && options.allSatisfy { AgentPeek.holdsOption($0.label) } ? whole : nil
        }
        return questions.count == asked.count ? questions : nil
    }

    private static func notification(_ payload: AgentFields, agent: AgentKind) -> AgentHookEvent.Kind? {
        let words = payload.string("message", "body", "title").map { AgentText.line($0) } ?? "Needs you"
        switch payload.string("notification_type") {
        case "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input", "ToolPermission", "quota_auto_resume_stale":
            return .calling(words)
        case .some: return nil
        // Claude names every kind it sends. A script that sends none has something to say.
        case nil: return agent == .claude ? nil : .calling(words)
        }
    }

    private static func failure(_ payload: AgentFields) -> String {
        switch payload.string("error") {
        case "rate_limit": "The plan's limit is reached."
        case "authentication_failed", "oauth_org_not_allowed", "cloud_credential_error": "It needs a new sign-in."
        case "billing_error", "account_on_hold": "There is a problem with the account."
        case "server_error": "The service is not answering."
        case "max_output_tokens": "The answer was too long."
        default: AgentText.prose(payload.string("last_assistant_message", "error_details", "message", "error") ?? "It ended with an error.")
        }
    }

    private static func model(_ payload: AgentFields) -> String? {
        guard let name = payload.object("model")?.string("display_name", "id") ?? payload.string("model", "modelName") else { return nil }
        // "claude-opus-5-6-20261001[1m]" is shown as "Opus 5.6".
        var parts = name.replacingOccurrences(of: "\\[.*\\]", with: "", options: .regularExpression).split(separator: "-").map(String.init)
        guard parts.first == "claude" else { return name }
        parts.removeFirst()
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        guard let family = parts.first else { return name }
        return [family.capitalized, parts.dropFirst().joined(separator: ".")].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - Tools

    /// "mcp__github__create_issue" is shown as "github create issue".
    private static func toolName(_ raw: String) -> String {
        guard raw.hasPrefix("mcp__") else { return raw }
        return raw.dropFirst(5).replacingOccurrences(of: "__", with: " ").replacingOccurrences(of: "_", with: " ")
    }

    private static let pathKeys = ["file_path", "filePath", "notebook_path", "path", "Path", "TargetFile", "AbsolutePath", "DirectoryPath"]
    private static let commandKeys = ["command", "CommandLine", "cmd"]
    private static let oldTextKeys = ["old_string", "oldString", "Target", "TargetContent"]
    private static let newTextKeys = ["new_string", "newString", "Replacement", "ReplacementContent"]
    private static let contentKeys = ["content", "Content", "CodeContent", "file_text"]

    /// What the agent gives the tool, whatever form it has.
    private static func toolInput(_ payload: AgentFields) -> Any? {
        let names = ["tool_input", "toolInput", "input"], call = payload.object("toolCall")
        return names.lazy.compactMap { payload.object($0)?.raw }.first ?? call?.object("args")?.raw
            ?? names.lazy.compactMap { payload.raw[$0] }.first { !($0 is NSNull) } ?? call?.raw["args"]
    }

    private static func toolCall(_ payload: AgentFields, folder: String?, context: Int? = 2) -> AgentToolCall {
        let call = payload.object("toolCall")
        let raw = payload.string("tool_name", "toolName", "tool") ?? call?.string("name") ?? "a tool"
        let input = AgentFields(toolInput(payload) as? [String: Any] ?? [:])
        let work = AgentWork(tool: raw)
        let path = input.string(pathKeys)
        let command = input.string(commandKeys)
        var subject = "", stage: AgentStage?

        switch work {
        case .edit:
            let diff = located(diff(input, path: path, isWholeFile: raw.lowercased().contains("write") || raw.lowercased().contains("create"), context: context), in: folder)
            subject = AgentText.fileName(diff?.path ?? path ?? "")
            stage = diff.map(AgentStage.diff)
        case .run:
            subject = AgentText.line(command ?? input.string("description") ?? "", limit: 80)
            stage = command.map { .command(AgentCommand($0)) }
        case .read: subject = path.map(AgentText.fileName) ?? ""
        case .search: subject = input.string("pattern", "query", "Query", "Pattern").map { AgentText.line($0, limit: 60) } ?? path.map(AgentText.fileName) ?? ""
        case .browse:
            let address = input.string("url", "Url")
            subject = address.flatMap { URL(string: $0)?.host } ?? AgentText.line(input.string("query", "Query") ?? address ?? "", limit: 60)
        case .delegate, .other: subject = AgentText.line(input.string("description", "title", "name", "query") ?? "", limit: 80)
        case .plan: subject = ""
        }
        let name = toolName(raw)
        return AgentToolCall(id: payload.id("tool_use_id", "toolUseId", "toolCallId") ?? call?.id("id"), name: name, work: work, subject: subject,
                             stage: stage ?? .tool(work: work, name: name, subject: subject))
    }

    /// The call as it looks once its result is known.
    private static func ended(_ call: AgentToolCall, _ payload: AgentFields, failed: Bool, folder: String?) -> AgentToolCall {
        var call = call
        switch call.stage {
        case .command(let command):
            call.stage = .command(AgentCommand(command.text, output: output(payload), outcome: failed ? .failed : .succeeded))
        case .diff(let diff):
            if let exact = located(patch(payload, path: diff.path), in: folder) { call.stage = .diff(exact) }
        case .tool where call.work == .edit:
            if let diff = located(patch(payload, path: call.subject), in: folder) { call.stage = .diff(diff) }
        default: break
        }
        return call
    }

    /// What a command wrote, without the lines an agent adds to say how it ended. The island shows that already.
    private static func report(_ text: String) -> (shown: String, failed: Bool) {
        var lines = text.components(separatedBy: .newlines)[...]
        var failed = false
        func dropEmpty() { while let line = lines.first, line.allSatisfy(\.isWhitespace) { lines.removeFirst() } }
        for mark in ["Exit code ", "Command exited with code ", "Command output:", "(no output"] {
            dropEmpty()
            guard let line = lines.first, line.hasPrefix(mark) else { continue }
            if mark.hasSuffix("code ") { failed = Int(line.dropFirst(mark.count).prefix { $0.isNumber || $0 == "-" }) != 0 }
            lines.removeFirst()
        }
        return (lines.joined(separator: "\n"), failed)
    }

    private static func output(_ payload: AgentFields) -> [String] {
        if let error = payload.string("error") { return AgentText.output(report(error).shown) }
        func text(_ value: Any?) -> String? {
            switch value {
            case let text as String:
                // Cursor writes the result as JSON inside a text.
                if text.hasPrefix("{"), let inner = AgentFields(Data(text.utf8)), let shown = self.text(of: inner) { return shown }
                return text
            case let object as [String: Any]: return self.text(of: AgentFields(object))
            case let parts as [[String: Any]]: return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            default: return nil
            }
        }
        for key in ["tool_response", "tool_result", "tool_output", "result", "output"] {
            if let shown = text(payload.raw[key]) { return AgentText.output(report(shown).shown) }
        }
        return []
    }

    private static func text(of result: AgentFields) -> String? {
        let streams = [result.text("stdout", "output", "text_result_for_llm", "returnDisplay", "llmContent"), result.text("stderr")]
            .compactMap { $0 }.filter { !$0.isEmpty }
        if !streams.isEmpty { return streams.joined(separator: "\n") }
        return result.list("content")?.compactMap { $0.string("text") }.joined(separator: "\n")
    }

    // MARK: - Changes to files

    private static func patchText(_ input: AgentFields) -> String? {
        input.string("patch", "diff") ?? input.string("command", "input").flatMap { $0.contains("*** Begin Patch") ? $0 : nil }
    }

    /// Every file a change writes, moves or deletes.
    private static func changedFiles(_ payload: AgentFields) -> [String] {
        let input = AgentFields(toolInput(payload) as? [String: Any] ?? [:])
        let given = input.string(pathKeys).map { [$0] } ?? [], lines = patchText(input)?.components(separatedBy: "\n") ?? []
        return given + lines.indices.flatMap { index -> [String] in
            if let names = header(lines[index], lines.dropFirst(index + 1).first) { return [names.old, names.new].filter { $0 != noFile } }
            return (fileMarks + ["+++ b/", "--- a/", "rename to "]).first(where: lines[index].hasPrefix).map { [rest(of: lines[index], after: $0)] } ?? []
        }
    }

    /// The files with their places on the disk, because the folder an agent works in can change.
    private static func located(_ diff: AgentDiff?, in folder: String?) -> AgentDiff? {
        guard var diff else { return nil }
        func place(_ path: String) -> String { AgentChangedFile.location(of: path, in: folder) ?? path }
        for index in diff.files.indices { (diff.files[index].path, diff.files[index].oldPath) = (place(diff.files[index].path), diff.files[index].oldPath.map(place)) }
        return diff
    }

    private static func diff(_ input: AgentFields, path: String?, isWholeFile: Bool, context: Int?) -> AgentDiff? {
        if let text = patchText(input) { return patch(text, path: path) }
        guard let path else { return nil }
        func change(_ fields: AgentFields) -> AgentDiff? {
            guard let new = fields.text(newTextKeys) else { return nil }
            return AgentDiff(path: path, old: fields.text(oldTextKeys) ?? "", new: new, context: context)
        }
        if let one = change(input) { return one }
        if let several = input.list("edits", "ReplacementChunks")?.compactMap(change), !several.isEmpty {
            return AgentDiff(path: path, added: several.reduce(0) { $0 + $1.added }, removed: several.reduce(0) { $0 + $1.removed }, lines: several.flatMap(\.lines))
        }
        guard isWholeFile, let content = input.text(contentKeys) else { return nil }
        return AgentDiff(path: path, old: "", new: content, firstLine: 1, context: context)
    }

    /// What the agent says it changed: with line numbers, and with the lines around it.
    private static func patch(_ payload: AgentFields, path: String) -> AgentDiff? {
        let response = payload.object("tool_response", "tool_result")
        if let hunks = response?.list("structuredPatch"), !hunks.isEmpty {
            let lines = hunks.flatMap { hunk in
                numbered(hunk.strings("lines"), old: Int(hunk.number("oldStart") ?? 1), new: Int(hunk.number("newStart") ?? 1))
            }
            return make(lines, path: path)
        }
        // A name without its folder may be all the agent told before. The patch has the whole path.
        return response?.string("patch").flatMap { (path.contains("/") ? nil : patch($0, path: nil)) ?? patch($0, path: path) }
    }

    /// What stands before the name of a file in the form that Codex writes.
    static let fileMarks = ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "]
    /// The name a unified diff gives to a file that is not there before or after the change.
    static let noFile = "/dev/null"

    /// The names of a file before and after the change, from the two lines of a unified diff that name it. Each of them alone could be
    /// a line of the change.
    static func header(_ line: String, _ next: String?) -> (old: String, new: String)? {
        guard line.hasPrefix("--- "), let next, next.hasPrefix("+++ ") else { return nil }
        return (rest(of: line, after: line.hasPrefix("--- a/") ? "--- a/" : "--- "), rest(of: next, after: next.hasPrefix("+++ b/") ? "+++ b/" : "+++ "))
    }

    static func rest(of line: String, after mark: String) -> String { line.dropFirst(mark.count).trimmingCharacters(in: .whitespaces) }

    /// Reads a unified diff, or the `*** Begin Patch` form Codex writes. Several files count together, and the first one is shown.
    static func patch(_ text: String, path: String?) -> AgentDiff? {
        var file = path
        var isFirst = true
        var hunk: [String] = [], shown: [AgentDiffLine] = []
        var (old, new) = (0, 0)
        var files: [AgentChangedFile] = [], oldName = "", lead = 0
        func close() {
            if isFirst, !hunk.isEmpty { (shown, lead) = (shown + numbered(hunk, old: old, new: new), max(0, files.count - 1)) }
            hunk = []
        }
        for line in text.components(separatedBy: "\n") {
            if let mark = ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/", "+++ "].first(where: line.hasPrefix) {
                close()
                var name = String(line.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
                let isDeleted = name == "/dev/null" || mark.contains("Delete")
                // A file that is deleted has a name only in the line before.
                if name == "/dev/null" { name = oldName }
                if shown.isEmpty { if file == nil || mark.hasPrefix("***") || !files.isEmpty { file = name } } else { isFirst = false }
                files.append(AgentChangedFile(files.isEmpty ? file ?? name : name))
                files[files.count - 1].isDeleted = isDeleted
                if mark == "+++ b/", !oldName.isEmpty, oldName != name, oldName != "/dev/null" { files[files.count - 1].oldPath = oldName }
                oldName = ""
                (old, new) = mark.contains("Add") ? (1, 1) : (0, 0)
            } else if line.hasPrefix("*** Move to: "), let last = files.indices.last {
                files[last].oldPath = files[last].path
                files[last].path = String(line.dropFirst(13)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("@@") {
                close()
                // `@@ -10,2 +10,3 @@`. A range of one line has no count.
                let ranges = line.split(separator: " ").dropFirst().prefix(2)
                func start(_ mark: String) -> Int { ranges.first { $0.hasPrefix(mark) }.flatMap { Int($0.dropFirst().prefix(while: \.isNumber)) } ?? 0 }
                (old, new) = (start("-"), start("+"))
            } else if line.hasPrefix("--- ") {
                oldName = String(line.dropFirst(line.hasPrefix("--- a/") ? 6 : 4)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("***") || line.hasPrefix("Index:") || line.hasPrefix("===") || line.hasPrefix("diff ") || line.hasPrefix("\\") {
                continue
            } else if let mark = line.first, "+- ".contains(mark) {
                hunk.append(line)
                if files.isEmpty { files.append(AgentChangedFile(file ?? "")) }
                if mark == "+" { files[files.count - 1].added += 1 } else if mark == "-" { files[files.count - 1].removed += 1 }
            }
        }
        close()
        let added = files.reduce(0) { $0 + $1.added }, removed = files.reduce(0) { $0 + $1.removed }
        // A file can also go or move without a line of it in the patch.
        guard !files.isEmpty, let file else { return nil }
        // The file whose lines are shown leads the list, also after one that went without a line.
        files.insert(files.remove(at: lead), at: 0)
        return AgentDiff(path: file, added: added, removed: removed, lines: AgentDiff.near(shown, context: 2), files: files)
    }

    /// `old` and `new` are the line numbers the lines start at, or 0 when unknown.
    private static func numbered(_ lines: [String], old: Int, new: Int) -> [AgentDiffLine] {
        var (old, new) = (old, new)
        let isKnown = new > 0
        return lines.compactMap { line in
            let text = String(line.dropFirst())
            switch line.first {
            case "+": defer { new += 1 }; return AgentDiffLine(.added, text, number: isKnown ? new : nil)
            case "-": defer { old += 1 }; return AgentDiffLine(.removed, text, number: isKnown ? old : nil)
            case " ": defer { old += 1; new += 1 }; return AgentDiffLine(.context, text, number: isKnown ? new : nil)
            default: return nil
            }
        }
    }

    private static func make(_ lines: [AgentDiffLine], path: String) -> AgentDiff {
        AgentDiff(path: path, added: lines.count { $0.kind == .added }, removed: lines.count { $0.kind == .removed }, lines: AgentDiff.near(lines, context: 2))
    }

    private static func lastWords(_ payload: AgentFields) -> String? { payload.string("last_assistant_message", "prompt_response", "message", "summary") }

    // MARK: - The agent's to-do list

    private static func tasks(_ payload: AgentFields, tool: String) -> AgentTaskChange? {
        let input = payload.object("tool_input", "input") ?? AgentFields([:])
        func state(_ word: String?) -> AgentTasks.State? {
            switch word {
            case "completed", "done": .done
            case "in_progress", "current": .current
            case "pending", "open": .open
            default: nil
            }
        }
        if let items = input.list("todos", "plan") {
            return .list(AgentTasks(items.enumerated().compactMap { index, item in
                item.string("content", "step", "title").map { .init(id: item.id("id") ?? String(index), title: AgentText.line($0, limit: 80), state: state(item.string("status")) ?? .open) }
            }))
        }
        switch tool {
        case "TaskCreate":
            guard let task = payload.object("tool_response")?.object("task"), let id = task.id("id"), let title = task.string("subject") ?? input.string("subject") else { return nil }
            return .add(id: id, title: AgentText.line(title, limit: 80))
        case "TaskUpdate":
            guard let id = input.id("taskId") else { return nil }
            return input.string("status") == "deleted" ? .remove(id: id) : state(input.string("status")).map { .set(id: id, $0) }
        default: return nil
        }
    }

    // MARK: - Answers

    /// The answer as Lilt sends it to the process that waits. Empty means that Lilt gives none.
    public static func encode(_ answer: AgentAnswer) -> Data {
        switch answer {
        case .allow: json(["answer": "allow"])
        case .always: json(["answer": "always"])
        case .deny: json(["answer": "deny"])
        case .answers(let labels): json(["answer": "answers", "labels": labels])
        case .say(let words): json(["answer": "say", "words": words])
        case .elsewhere: Data()
        }
    }

    public static func decode(_ data: Data) -> AgentAnswer {
        guard let fields = AgentFields(data) else { return .elsewhere }
        switch fields.string("answer") {
        case "allow": return .allow
        case "always": return .always
        case "deny": return .deny
        case "answers": return (fields.raw["labels"] as? [[String]]).map(AgentAnswer.answers) ?? .elsewhere
        case "say": return fields.string("words").map(AgentAnswer.say) ?? .elsewhere
        default: return .elsewhere
        }
    }

    /// What the agent reads from its hook. Nothing means that the agent asks the user itself.
    /// - Parameter payload: The hook's payload as the agent wrote it, which may hold more than Lilt was sent.
    public static func output(_ answer: AgentAnswer, agent: AgentKind, payload data: Data) -> Data {
        guard answer != .elsewhere, let payload = AgentFields(data) else { return Data() }
        guard agent == .claude || agent == .codex else { return encode(answer) }
        if case .say(let words) = answer, let name = payload.string("hook_event_name"), let carrier = carriers[name] {
            return switch carrier {
            case .beside: json(["hookSpecificOutput": ["hookEventName": name, "additionalContext": note(words)]])
            case .instead: json(["decision": "block", "reason": note(words)])
            }
        }
        var decision: [String: Any] = [:]
        switch answer {
        case .allow, .always, .answers:
            decision["behavior"] = "allow"
            var input = payload.raw["tool_input"] as? [String: Any]
            if case .answers(let labels) = answer {
                let questions = AgentFields(input ?? [:]).list("questions") ?? []
                input?["answers"] = Dictionary(zip(questions.compactMap { $0.string("question") }, labels.map { $0.joined(separator: ", ") }), uniquingKeysWith: { $1 })
            }
            // Claude wants the input of a question or a plan back, and Codex refuses any input.
            if agent == .claude, ["AskUserQuestion", "ExitPlanMode"].contains(payload.string("tool_name")) { decision["updatedInput"] = input }
            if answer == .always { decision["updatedPermissions"] = payload.raw["permission_suggestions"] }
        case .deny:
            decision["behavior"] = "deny"
            decision["message"] = payload.string("tool_name") == "ExitPlanMode" ? "The user wants to keep planning." : "The user said no."
        case .say(let words):
            decision["behavior"] = "deny"
            decision["message"] = (payload.string("tool_name") == "ExitPlanMode" ? "The user wants to keep planning, and wrote:\n" : "The user said no, and wrote:\n") + words
        case .elsewhere: break
        }
        return json(["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])
    }

    /// The user's words, with who they are from. An agent is careful with a text in a hook that only gives orders.
    public static func note(_ words: String) -> String { "The user wrote this to you in Lilt, the app that shows them your work:\n\(words)" }

    private static func json(_ object: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()) + Data("\n".utf8)
    }
}
