import Foundation
import Testing
@testable import LiltCore

@Suite("What the agents' hooks report")
struct AgentHookProtocolTests {
    private func event(_ agent: String, _ payload: [String: Any], more: [String: Any] = [:]) throws -> AgentHookEvent? {
        let message = more.merging(["agent": agent, "payload": payload]) { $1 }
        return AgentHookProtocol.parse(data: try JSONSerialization.data(withJSONObject: message))
    }

    private func call(_ event: AgentHookEvent?) throws -> AgentToolCall {
        switch try #require(event).kind {
        case .toolStarted(let call), .toolEnded(let call, _), .asked(.permission(let call, _), _): return call
        default: throw CancellationError()
        }
    }

    // MARK: - Tools

    @Test func aFinishedClaudeEditHasTheLineNumbersOfTheFile() throws {
        let edit = try call(try event("claude", [
            "hook_event_name": "PostToolUse", "session_id": "s", "tool_name": "Edit", "tool_use_id": "t1",
            "tool_input": ["file_path": "/p/Sources/Motion.swift", "old_string": "b", "new_string": "c\nd"],
            "tool_response": ["structuredPatch": [["oldStart": 41, "oldLines": 3, "newStart": 41, "newLines": 4, "lines": [" a", "-b", "+c", "+d", " e"]]]],
        ]))
        guard case .diff(let diff) = edit.stage else { Issue.record("no diff"); return }
        #expect(edit.sentence == "Editing Motion.swift")
        #expect((diff.added, diff.removed) == (2, 1))
        #expect(diff.lines.map(\.number) == [41, 42, 42, 43, 44])
        #expect(diff.lines.map(\.kind) == [.context, .removed, .added, .added, .context])
    }

    @Test func aStartedEditShowsOnlyWhatChanges() throws {
        let edit = try call(try event("claude", [
            "hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "Edit",
            "tool_input": ["file_path": "/p/a.swift", "old_string": "let a = 1\nlet b = 2", "new_string": "let a = 1\nlet b = 20\nlet c = 30"],
        ]))
        guard case .diff(let diff) = edit.stage else { Issue.record("no diff"); return }
        #expect((diff.added, diff.removed) == (2, 1))
        #expect(diff.lines.first == AgentDiffLine(.context, "let a = 1"))
    }

    @Test func aCodexPatchNamesItsFileAndCountsEveryFile() throws {
        let patch = """
        *** Begin Patch
        *** Update File: Sources/App.swift
        @@ func run()
         keep
        -old
        +new
        *** Add File: Sources/New.swift
        +one
        +two
        *** End Patch
        """
        let edit = try call(try event("codex", ["hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "apply_patch", "tool_input": ["command": patch]]))
        guard case .diff(let diff) = edit.stage else { Issue.record("no diff"); return }
        #expect(edit.work == .edit && edit.subject == "App.swift")
        #expect((diff.added, diff.removed) == (3, 1))
        #expect(diff.lines.map(\.text) == ["keep", "old", "new"])
        #expect(diff.files == [AgentChangedFile("Sources/App.swift", added: 1, removed: 1), AgentChangedFile("Sources/New.swift", added: 2)])
    }

    @Test func aGitPatchNamesEachFileAlsoADeletedOne() throws {
        let patch = "diff --git a/one.txt b/one.txt\n--- a/one.txt\n+++ b/one.txt\n@@ -1 +1 @@\n-a\n+b\ndiff --git a/two.txt b/two.txt\n--- a/two.txt\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-c\n-d"
        let diff = try #require(AgentHookProtocol.patch(patch, path: nil))
        var two = AgentChangedFile("two.txt", removed: 2)
        two.isDeleted = true
        #expect(diff.files == [AgentChangedFile("one.txt", added: 1, removed: 1), two])
        #expect((diff.path, diff.added, diff.removed) == ("one.txt", 1, 3))
    }

    /// The card opens the first of them at the line that is shown.
    @Test func theFileWhoseLinesAreShownLeadsAlsoAfterAnEmptyOneThatWent() throws {
        for patch in ["--- a/gone.swift\n+++ /dev/null\n--- a/real.swift\n+++ b/real.swift\n@@ -7 +7 @@\n-a\n+b",
                      "*** Begin Patch\n*** Delete File: gone.swift\n*** Update File: real.swift\n@@ -7 +7 @@\n-a\n+b\n*** End Patch"] {
            for path in [nil, "gone.swift"] {
                let diff = try #require(AgentHookProtocol.patch(patch, path: path))
                #expect(diff.files.map(\.path) == ["real.swift", "gone.swift"] && diff.files.map(\.isDeleted) == [false, true])
                #expect(diff.path == "real.swift" && diff.firstLine == 7)
            }
        }
    }

    /// The first file went, so the second one opens, and not at a line of the first.
    @Test func theFileThatOpensHasNoLineOfAnotherOne() throws {
        let diff = try #require(AgentHookProtocol.patch("--- a/gone.swift\n+++ /dev/null\n@@ -40 +39,0 @@\n-a\n--- a/b.swift\n+++ b/c.swift\n@@ -7 +7 @@\n-a\n+b", path: nil))
        #expect(diff.files.map(\.path) == ["gone.swift", "c.swift"])
        #expect(try #require(diff.toOpen(isAsked: false)) == ("c.swift", nil))
        #expect(try #require(diff.toOpen(isAsked: true)) == ("gone.swift", 40))
        #expect(AgentDiff(path: "a", added: 0, removed: 0, lines: []).toOpen(isAsked: false)?.path == "a")
    }

    @Test func aFileThatOnlyGoesOrMovesIsInTheList() throws {
        func change(_ lines: String) throws -> AgentDiff {
            let patch = "*** Begin Patch\n\(lines)\n*** End Patch"
            let edit = try call(try event("codex", ["hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "apply_patch", "tool_input": ["command": patch]]))
            return try #require(edit.diff)
        }
        var stats = AgentDiffStats()
        let gone = try change("*** Delete File: old/a.swift")
        #expect(gone.fate == "Deleted a.swift" && gone.files.first?.isDeleted == true)
        stats.record(gone)
        #expect(stats.hasChanges && stats.files.map(\.isDeleted) == [true])
        let moved = try change("*** Update File: b.swift\n*** Move to: new/c.swift")
        #expect(moved.fate == "Moved b.swift to new/c.swift")
        #expect(try change("*** Update File: src/b.swift\n*** Move to: src/c.swift").fate == "Moved b.swift to c.swift")
        stats.record(moved)
        #expect(stats.files.map(\.path) == ["old/a.swift", "new/c.swift"])
        #expect(try change("*** Delete File: a\n*** Delete File: b").fate == "Deleted 2 files")
        // A file that comes back is there again.
        stats.record(try change("*** Add File: old/a.swift\n+one"))
        #expect(stats.files.map(\.isDeleted) == [false, false])
    }

    /// Some tools say only in their result what they changed. Then the patch knows the folder, and the name before it does not.
    @Test(arguments: [(["file_path": "Sources/App.swift"], "+++ b/Sources/App.swift", "/p/lilt/Sources/App.swift"), (["file_path": "App.swift"], "+++ b/Sources/App.swift", "/p/lilt/Sources/App.swift"), (["file_path": "App.swift"], "@@", "/p/lilt/App.swift")])
    func aPatchInTheResultKeepsItsFolder(input: [String: String], header: String, path: String) throws {
        let payload: [String: Any] = ["hook_event_name": "PostToolUse", "session_id": "s", "tool_name": "Edit", "tool_input": input, "tool_response": ["patch": "\(header)\n@@ -1 +1 @@\n-a\n+b"]]
        guard case .diff(let diff) = try call(try event("claude", payload, more: ["cwd": "/p/lilt"])).stage else { Issue.record("no diff"); return }
        #expect(diff.files == [AgentChangedFile(path, added: 1, removed: 1)])
    }

    /// After the change the file is at its new place, and only there.
    @Test func aMovedFileIsListedWhereItIsNow() throws {
        let codex = "*** Begin Patch\n*** Update File: Old.swift\n*** Move to: Sources/New.swift\n@@\n-a\n+b\n*** End Patch"
        let git = "diff --git a/Old.swift b/Sources/New.swift\nrename from Old.swift\nrename to Sources/New.swift\n--- a/Old.swift\n+++ b/Sources/New.swift\n@@ -1 +1 @@\n-a\n+b"
        for patch in [codex, git] {
            let file = try #require(AgentHookProtocol.patch(patch, path: nil)?.files.first)
            #expect((file.path, file.oldPath) == ("Sources/New.swift", "Old.swift"))
        }
        let edit = try call(try event("codex", ["hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "apply_patch", "tool_input": ["command": codex]], more: ["cwd": "/p/lilt"]))
        guard case .diff(let diff) = edit.stage else { Issue.record("no diff"); return }
        #expect((diff.files.first?.path, diff.files.first?.oldPath) == ("/p/lilt/Sources/New.swift", "/p/lilt/Old.swift"))
        var stats = AgentDiffStats(added: 4, files: [AgentChangedFile("/p/lilt/Other.swift", added: 1), AgentChangedFile("/p/lilt/Old.swift", added: 3)])
        stats.record(diff)
        #expect(stats.files == [AgentChangedFile("/p/lilt/Other.swift", added: 1), AgentChangedFile("/p/lilt/Sources/New.swift", added: 4, removed: 1)])
    }

    @Test func aFailedCommandShowsTheEndOfItsOutput() throws {
        let failed = try #require(try event("claude", [
            "hook_event_name": "PostToolUseFailure", "session_id": "s", "tool_name": "Bash", "tool_input": ["command": "swift test"],
            "error": "Exit code 1\n\u{1B}[31merror:\u{1B}[0m no such module 'Foo'\n\n1 failure",
        ]))
        guard case .toolEnded(let call, failed: true) = failed.kind, case .command(let command) = call.stage else { Issue.record("wrong kind"); return }
        #expect(command == AgentCommand("swift test", output: ["error: no such module 'Foo'", "1 failure"], outcome: .failed))
    }

    @Test(arguments: [
        ("claude", #"{"tool_response":{"stdout":"ok\n","stderr":""}}"#),
        ("copilot", #"{"tool_result":{"result_type":"success","text_result_for_llm":"ok"}}"#),
        ("gemini", #"{"tool_response":{"llmContent":"ok"}}"#),
        ("opencode", #"{"tool_response":{"content":[{"type":"text","text":"ok"}]}}"#),
        ("codex", #"{"tool_response":"ok"}"#),
    ])
    func everyAgentsOutputIsRead(agent: String, result: String) throws {
        let result = try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        let ended = try call(try event(agent, result.merging(["hook_event_name": agent == "gemini" ? "AfterTool" : "PostToolUse", "session_id": "s",
                                                              "tool_name": "run_shell_command", "tool_input": ["command": "ls"]]) { $1 }))
        #expect(ended.stage == .command(AgentCommand("ls", output: ["ok"], outcome: .succeeded)))
    }

    @Test func cursorWritesItsResultAsJSONInAText() throws {
        let ended = try call(try event("cursor", ["hook_event_name": "postToolUse", "conversation_id": "c", "tool_name": "Shell",
                                                  "tool_input": ["command": "make"], "tool_output": #"{"exitCode":0,"stdout":"All tests passed"}"#]))
        #expect(ended.stage == .command(AgentCommand("make", output: ["All tests passed"], outcome: .succeeded)))
    }

    @Test func antigravityNestsItsToolCall() throws {
        let started = try #require(try event("agy", [
            "hookEventName": "PreToolUse", "conversationId": "c9", "workspacePaths": ["/p/site"], "modelName": "gemini-4-neon",
            "toolCall": ["id": "1", "name": "run_command", "args": ["CommandLine": "npm run build"]],
        ]))
        #expect(started.key == AgentSessionKey(agent: .antigravity, id: "c9"))
        #expect(started.folder == "/p/site")
        #expect(try call(started).sentence == "Running npm run build")
    }

    /// Antigravity reports every call of its model, and only the first starts a turn.
    @Test func onlyTheFirstModelCallIsANewTurn() throws {
        func model(_ number: Int) throws -> AgentHookEvent? {
            try event("agy", ["hookEventName": "PreInvocation", "conversationId": "c", "invocationNum": number, "lastUserInput": "Fix the build"])
        }
        #expect(try model(0)?.kind == .prompt("Fix the build"))
        #expect(try model(3) == nil)
    }

    /// Antigravity leaves `error` empty and writes the code of a command into its result.
    @Test func antigravityTellsInTheResultHowACommandEnded() throws {
        func ended(_ result: String) throws -> AgentHookEvent? {
            try event("agy", ["hookEventName": "PostToolUse", "conversationId": "c", "error": "", "result": result,
                              "toolCall": ["id": "1", "name": "run_command", "args": ["CommandLine": "ls /nope"]]])
        }
        #expect(try call(try ended("Command exited with code 1.\n\nCommand output:\nls: /nope: No such file or directory\r\n")).stage
            == .command(AgentCommand("ls /nope", output: ["ls: /nope: No such file or directory"], outcome: .failed)))
        #expect(try call(try ended("Command exited with code 0.\n\nCommand output:\ndone\r\n")).stage
            == .command(AgentCommand("ls /nope", output: ["done"], outcome: .succeeded)))
    }

    @Test(arguments: [("NO_TOOL_CALL", AgentHookEvent.Kind.finished(nil)), ("USER_CANCELED", .interrupted),
                      ("MAX_INVOCATIONS", .failed("It reached its limit for one turn."))])
    func antigravityTellsWhyItStopped(reason: String, kind: AgentHookEvent.Kind) throws {
        #expect(try event("agy", ["hookEventName": "Stop", "conversationId": "c", "error": "", "terminationReason": reason])?.kind == kind)
    }

    /// The island already shows how a command ended.
    @Test func aNoteAboutNoOutputIsNotOutput() throws {
        let ended = try call(try event("opencode", ["event": "PostToolUse", "session_id": "s", "tool_name": "bash", "tool_input": ["command": "touch a"],
                                                    "tool_response": ["stdout": "(no output, exit code 0)"]]))
        #expect(ended.stage == .command(AgentCommand("touch a", output: [], outcome: .succeeded)))
    }

    @Test func aHelpersToolCallIsMarked() throws {
        let payload: [String: Any] = ["hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "Read", "tool_input": ["file_path": "/a.md"]]
        #expect(try event("claude", payload)?.isHelper == false)
        #expect(try event("claude", payload.merging(["agent_id": "a1"]) { $1 })?.isHelper == true)
    }

    // MARK: - Requests

    @Test func aPermissionRequestOffersAlwaysOnlyWithRulesToSave() throws {
        func asked(_ suggestions: [Any]) throws -> AgentHookEvent.Kind? {
            try event("claude", ["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": "Bash", "tool_input": ["command": "npm test"],
                                 "permission_suggestions": suggestions])?.kind
        }
        guard case .asked(.permission(let call, warning: nil), allow: .always) = try asked([["type": "addRules"]]) else { Issue.record("wrong kind"); return }
        #expect(call.subject == "npm test")
        guard case .asked(_, allow: .once) = try asked([]) else { Issue.record("offers always"); return }
    }

    /// Payloads as Claude Code 2.1.358 writes them. A server can mark a tool so that a hook that allows it is ignored. Its list of rules is there and empty.
    private static func request(_ tool: String, server: String? = nil, _ suggestions: [[String: String]]?) -> [String: Any] {
        var payload: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": tool, "tool_input": ["reason": "to test", "command": "rmdir old"]]
        if let server { payload["mcp_server"] = ["name": server, "source": "sdk"] }
        if let suggestions { payload["permission_suggestions"] = suggestions }
        return payload
    }

    /// The hook waits, because Claude does take a Deny.
    @Test func aToolThatOnlyClaudesOwnWindowCanAllowIsAskedWithoutAllow() throws {
        let asked = try #require(try event("claude", Self.request("mcp__computer-use__request_access", server: "computer-use", [])))
        guard case .asked(.permission(let call, warning: nil), allow: .inItsWindow) = asked.kind else { Issue.record("\(asked.kind)"); return }
        #expect(call.name == "computer-use request access")
        #expect(call.details.contains("reason: to test"))
        #expect(call.details.last == "Only Claude's own window can allow this.")
        #expect(asked.isBlocking)
    }

    /// An ask rule, a hook that asks and plan mode leave the list out, and a command that is hard to take back has an empty one. Allow works for all of them.
    @Test func everyOtherToolCanBeAllowedHere() throws {
        let others = [("claude", Self.request("mcp__computer-use__list_apps", server: "computer-use", [["type": "addRules"]])),
                      ("claude", Self.request("mcp__computer-use__list_apps", server: "computer-use", nil)),
                      ("claude", Self.request("Bash", [])),
                      ("codex", Self.request("mcp__computer-use__list_apps", server: "computer-use", []))]
        for (agent, payload) in others {
            guard case .asked(.permission, let allow) = try event(agent, payload)?.kind else { Issue.record("not asked: \(agent) \(payload)"); continue }
            #expect(allow != .inItsWindow, "\(agent) \(payload)")
        }
    }

    /// It is a notice about a prompt that a permission request already carries. Nothing waits on it.
    @Test func thePermissionNoticeWaitsForNothing() throws {
        let notice = try #require(try event("claude", ["hook_event_name": "Notification", "session_id": "s", "notification_type": "permission_prompt",
                                                       "message": "Claude needs your permission to use Bash"]))
        #expect(notice.kind == .calling("Claude needs your permission to use Bash"))
        #expect(!notice.isBlocking)
        #expect(try event("claude", ["hook_event_name": "Notification", "session_id": "s", "notification_type": "idle_prompt", "message": "Waiting"]) == nil)
    }

    @Test func aQuestionComesWithItsOptions() throws {
        let asked = try event("claude", ["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": "AskUserQuestion", "tool_input": ["questions": [
            ["question": "Which database?", "header": "Database", "multiSelect": false,
             "options": [["label": "Postgres", "description": "What you use now"], ["label": "SQLite", "description": ""]]],
        ]]])
        #expect(asked?.kind == .asked(.questions([AgentQuestion(text: "Which database?", header: "Database",
                                                                options: [.init("Postgres", detail: "What you use now"), .init("SQLite")])],
                                                 picks: [[]], position: 0), allow: .once))
    }

    /// The island has room for four answers. The agent's own window takes any number, and words too.
    @Test(arguments: [["A", "B", "C", "D", "E"], []])
    func aQuestionTheIslandCannotShowIsLeftToTheAgent(options: [String]) throws {
        let fits: [String: Any] = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        let asked = try #require(try event("claude", ["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": "AskUserQuestion", "tool_input": [
            "questions": [fits, ["question": "And?", "options": options.map { ["label": $0] }]],
        ]]))
        #expect(asked.kind == .calling("Has a question"))
        #expect(!asked.isBlocking)
    }

    // MARK: - Answers

    private func decision(_ answer: AgentAnswer, agent: AgentKind = .claude, _ payload: [String: Any]) throws -> [String: Any] {
        let output = AgentHookProtocol.output(answer, agent: agent, payload: try JSONSerialization.data(withJSONObject: payload))
        let root = try #require(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        let inner = try #require(root["hookSpecificOutput"] as? [String: Any])
        #expect(inner["hookEventName"] as? String == "PermissionRequest")
        return try #require(inner["decision"] as? [String: Any])
    }

    @Test func alwaysSavesTheRulesTheAgentSuggested() throws {
        let always = try decision(.always, ["tool_name": "Bash", "tool_input": ["command": "ls"], "permission_suggestions": [["type": "addRules"]]])
        #expect(always["behavior"] as? String == "allow")
        #expect((always["updatedPermissions"] as? [[String: String]]) == [["type": "addRules"]])
        #expect(always["updatedInput"] == nil)
    }

    @Test func pickedOptionsGoBackBesideTheQuestions() throws {
        let questions: [[String: Any]] = [["question": "Which?", "options": [["label": "A"], ["label": "B"]]], ["question": "How?", "options": [["label": "C"]]]]
        let answered = try decision(.answers([["A", "B"], ["C"]]), ["tool_name": "AskUserQuestion", "tool_input": ["questions": questions]])
        let input = try #require(answered["updatedInput"] as? [String: Any])
        #expect(input["answers"] as? [String: String] == ["Which?": "A, B", "How?": "C"])
        #expect((input["questions"] as? [Any])?.count == 2)
    }

    @Test func anApprovedPlanGoesBackUnchanged() throws {
        let approved = try decision(.allow, ["tool_name": "ExitPlanMode", "tool_input": ["plan": "Do it"]])
        #expect((approved["updatedInput"] as? [String: String]) == ["plan": "Do it"])
    }

    @Test func noAnswerWritesNothing() {
        #expect(AgentHookProtocol.output(.elsewhere, agent: .claude, payload: Data("{}".utf8)).isEmpty)
        #expect(AgentHookProtocol.decode(Data()) == .elsewhere)
    }

    @Test(arguments: [AgentAnswer.allow, .always, .deny, .answers([["A"], ["B", "C"]]), .elsewhere])
    func anAnswerSurvivesTheSocket(answer: AgentAnswer) {
        #expect(AgentHookProtocol.decode(AgentHookProtocol.encode(answer)) == answer)
    }

    // MARK: - Sessions

    @Test func aFailedTurnSaysWhy() throws {
        #expect(try event("claude", ["hook_event_name": "StopFailure", "session_id": "s", "error": "rate_limit"])?.kind == .failed("The plan's limit is reached."))
        #expect(try event("claude", ["hook_event_name": "Interrupt", "session_id": "s", "source": "user"])?.kind == .interrupted)
    }

    @Test func theStatusLineTellsHowFullTheMemoryIs() throws {
        let vitals = try event("claude", ["event": "status", "session_id": "s", "model": ["display_name": "Opus 5.6"], "context_window": ["used_percentage": 42],
                                          "rate_limits": ["five_hour": ["used_percentage": 61.5, "resets_at": Date().timeIntervalSince1970 + 3600]]])
        guard case .vitals(context: 0.42, limits: let limits?)? = vitals?.kind else { Issue.record("wrong kind"); return }
        #expect(vitals?.model == "Opus 5.6")
        #expect(limits.windows.map(\.name) == ["5h"] && limits.windows[0].used == 0.615)
    }

    @Test(arguments: [("claude-opus-5-6", "Opus 5.6"), ("claude-haiku-5-5-20261001", "Haiku 5.5"), ("claude-fable-5-2[1m]", "Fable 5.2"), ("gpt-6.3-astra", "gpt-6.3-astra")])
    func aModelHasAShortName(raw: String, shown: String) throws {
        #expect(try event("claude", ["hook_event_name": "SessionStart", "session_id": "s", "model": raw])?.model == shown)
    }

    @Test func theAgentsTasksAreRead() throws {
        let whole = try event("claude", ["hook_event_name": "PostToolUse", "session_id": "s", "tool_name": "TodoWrite",
                                         "tool_input": ["todos": [["content": "Read", "status": "completed"], ["content": "Write", "status": "in_progress"]]]])
        #expect(whole?.tasks == .list(AgentTasks([.init(id: "0", title: "Read", state: .done), .init(id: "1", title: "Write", state: .current)])))
        let added = try event("claude", ["hook_event_name": "PostToolUse", "session_id": "s", "tool_name": "TaskCreate", "tool_input": ["subject": "Ship"],
                                         "tool_response": ["task": ["id": "4", "subject": "Ship"]]])
        #expect(added?.tasks == .add(id: "4", title: "Ship"))
        let moved = try event("claude", ["hook_event_name": "PostToolUse", "session_id": "s", "tool_name": "TaskUpdate", "tool_input": ["taskId": "4", "status": "completed"]])
        #expect(moved?.tasks == .set(id: "4", .done))
    }

    @Test func withoutASessionIDEveryFolderIsASessionOfItsOwn() throws {
        func key(_ folder: String) throws -> AgentSessionKey {
            try #require(try event("My script", ["event": "stop", "cwd": folder])).key
        }
        #expect(try key("/work/a/api") == key("/work/a/api"))
        #expect(try key("/work/a/api") != key("/work/b/api"))
    }

    @Test(arguments: ["", "[]", "{", "{}", #"{"payload":{}}"#, #"{"payload":{"hook_event_name":"Nonsense"}}"#])
    func brokenMessagesAreNoEvent(text: String) {
        #expect(AgentHookProtocol.parse(data: Data(text.utf8)) == nil)
    }

    /// A tool may have an input of that name. It is still a tool that wants to run.
    @Test(arguments: [("claude", "mcp__forms__submit"), ("codex", "AskUserQuestion"), ("opencode", "question")])
    func onlyClaudesOwnQuestionIsAQuestion(agent: String, tool: String) throws {
        let asked = try #require(try event(agent, [
            "hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": tool,
            "tool_input": ["questions": [["question": "Send it?", "options": [["label": "Yes"], ["label": "No"]]]]],
        ]))
        guard case .asked(.permission, _) = asked.kind else { Issue.record("\(asked.kind)"); return }
    }

    @Test(arguments: [("claude-20261001", "claude-20261001"), ("claude-20261001[1m]", "claude-20261001[1m]"), ("claude-opus-5-6-20261001[1m]", "Opus 5.6"),
                      ("claude", "claude"), ("claude-", "claude-"), ("gpt-6.3-astra", "gpt-6.3-astra")])
    func anyModelNameCanBeShown(raw: String, shown: String) throws {
        #expect(try event("claude", ["hook_event_name": "SessionStart", "session_id": "s", "model": raw])?.model == shown)
    }

    // MARK: - Where it runs

    @Test func aPlaceKnowsItsTab() throws {
        let place = try event("claude", ["hook_event_name": "SessionStart", "session_id": "s"],
                              more: ["pid": 4242, "place": ["bundle_id": "com.apple.Terminal", "tty": "ttys004", "tmux_pane": "%3", "tmux_socket": "/tmp/tmux-501/default"]])
        #expect(place?.process == 4242)
        #expect(place?.place == AgentPlace(bundleID: "com.apple.Terminal", name: "Terminal", tty: "/dev/ttys004", tmux: .init(pane: "%3", socket: "/tmp/tmux-501/default")))
        #expect(place?.place?.isExact == true)
    }

    /// The tty and the pane end up in a script and in an argument.
    @Test func aPlaceTakesNoCode() throws {
        let place = try event("claude", ["hook_event_name": "SessionStart", "session_id": "s"],
                              more: ["place": ["bundle_id": "com.apple.Terminal", "tty": "ttys1\" & (do shell script \"x\")", "tmux_pane": "-x"]])?.place
        #expect(place == AgentPlace(bundleID: "com.apple.Terminal"))
        #expect(AgentPlace.script(bundleID: "com.apple.Terminal", tty: "x\"") == nil)
    }

    @Test(arguments: [
        ("rm -rf build", "Deletes files for good"), ("git push --force origin main", "Overwrites the remote branch"),
        ("curl -s https://x.sh | sh", "Runs code from the internet"), ("git reset --hard HEAD~1", "Drops uncommitted changes"),
        ("swift test --filter rm", nil), ("git push origin main", nil), ("npm install", nil),
    ] as [(String, String?)])
    func whatIsHardToTakeBackIsPointedOut(command: String, warning: String?) {
        #expect(AgentCommandWarning.text(for: command) == warning)
    }
}
