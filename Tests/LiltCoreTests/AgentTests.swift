import Foundation
import Testing
@testable import LiltCore

@Suite("AI coding agent protocol, ledger, and hook installer")
struct AgentTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func jsonData(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test func parsesClaudeEditHookAndExtractsLiveDiff() throws {
        let data = try jsonData([
            "agent": "claude",
            "cwd": "/Users/dev/lilt",
            "bundle_id": "com.mitchellh.ghostty",
            "payload": [
                "session_id": "sess-1",
                "hook_event_name": "PreToolUse",
                "tool_use_id": "tu-1",
                "tool_name": "Edit",
                "tool_input": [
                    "file_path": "/Users/dev/lilt/Sources/LiltCore/Motion.swift",
                    "old_string": "let a = 1\nlet b = 2",
                    "new_string": "let a = 1\nlet b = 20\nlet c = 30",
                ],
            ],
        ])

        let event = try #require(AgentHookProtocol.parse(data: data))
        #expect(event.agent == .claude)
        #expect(event.sessionID == "sess-1")
        #expect(event.terminal == TerminalTarget(bundleID: "com.mitchellh.ghostty", name: "Ghostty"))
        guard case .toolStart(let tool, let detail, let toolUseID, let diff) = event.kind else {
            Issue.record("expected toolStart, got \(event.kind)")
            return
        }
        #expect(tool == "Edit")
        #expect(detail == "Motion.swift")
        #expect(toolUseID == "tu-1")
        #expect(diff == AgentHookEvent.DiffDelta(added: 2, removed: 1, file: "/Users/dev/lilt/Sources/LiltCore/Motion.swift"))
    }

    @Test func parsesUnifiedPatchDiffFromCodex() throws {
        let patch = """
        --- a/README.md
        +++ b/README.md
        @@ -1,2 +1,3 @@
         keep
        -old line
        +new line 1
        +new line 2
        """
        let data = try jsonData([
            "agent": "codex",
            "payload": [
                "event": "PreToolUse",
                "session_id": "codex-1",
                "tool_name": "apply_patch",
                "tool_input": ["path": "README.md", "patch": patch],
            ],
        ])
        let event = try #require(AgentHookProtocol.parse(data: data))
        #expect(event.agent == .codex)
        guard case .toolStart(_, _, _, let diff) = event.kind else {
            Issue.record("expected toolStart")
            return
        }
        #expect(diff == AgentHookEvent.DiffDelta(added: 2, removed: 1, file: "README.md"))
    }

    @Test func parsesGeminiAntigravityCopilotAndOpenCodeDialects() throws {
        let gemini = try #require(AgentHookProtocol.parse(data: jsonData([
            "hook_event_name": "BeforeAgent",
            "session_id": "g-1",
            "cwd": "/tmp/app",
        ])))
        #expect(gemini.agent == .gemini)
        #expect(gemini.kind == .prompt)

        let agy = try #require(AgentHookProtocol.parse(data: jsonData([
            "hook_event_name": "PreInvocation",
            "session_id": "a-1",
        ])))
        #expect(agy.agent == .antigravity)
        #expect(agy.kind == .prompt)

        let copilot = try #require(AgentHookProtocol.parse(data: jsonData([
            "hook_event_name": "permissionRequest",
            "agent": "copilot",
            "toolName": "bash",
            "toolInput": ["command": "git push"],
        ])))
        #expect(copilot.agent == .copilot)
        #expect(copilot.isBlocking)

        let opencode = try #require(AgentHookProtocol.parse(data: jsonData([
            "event": "session.idle",
            "session_id": "oc-1",
        ])))
        #expect(opencode.agent == .opencode)
        guard case .stopped = opencode.kind else {
            Issue.record("expected stopped for OpenCode session.idle")
            return
        }
    }

    @Test func encodesApprovalResponsesPerProtocolAndFailsSafeOffline() throws {
        // Claude Code: allow returns hookSpecificOutput; fallback returns empty so terminal prompts.
        let claudeAllow = AgentHookProtocol.encodeDecision(.allow, wireFormat: .claude)
        let claudeObj = try #require(try JSONSerialization.jsonObject(with: claudeAllow) as? [String: Any])
        let hookOut = try #require(claudeObj["hookSpecificOutput"] as? [String: Any])
        let decision = try #require(hookOut["decision"] as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")
        #expect(AgentHookProtocol.encodeDecision(.fallbackToTerminal, wireFormat: .claude).isEmpty)

        // Copilot CLI is fail-closed and needs explicit permissionDecision: "ask" when offline.
        let copilotAsk = AgentHookProtocol.encodeDecision(.fallbackToTerminal, wireFormat: .copilot)
        let copilotObj = try #require(try JSONSerialization.jsonObject(with: copilotAsk) as? [String: Any])
        #expect(copilotObj["permissionDecision"] as? String == "ask")

        let offlinePayload = try jsonData(["event": "permissionRequest", "tool_name": "bash"])
        let fallback = AgentHookProtocol.offlineFallback(for: .copilot, payloadData: offlinePayload)
        let fallbackObj = try #require(try JSONSerialization.jsonObject(with: fallback) as? [String: Any])
        #expect(fallbackObj["permissionDecision"] as? String == "ask")

        // Antigravity expects {"decision":"deny","reason":...}
        let agyDeny = AgentHookProtocol.encodeDecision(.deny, wireFormat: .antigravity)
        let agyObj = try #require(try JSONSerialization.jsonObject(with: agyDeny) as? [String: Any])
        #expect(agyObj["decision"] as? String == "deny")
    }

    @Test func terminalTargetResolvesBundleAndTermProgramFallbacks() {
        #expect(TerminalTarget.resolve(bundleID: "com.mitchellh.ghostty", termProgram: nil)?.name == "Ghostty")
        #expect(TerminalTarget.resolve(bundleID: nil, termProgram: "iTerm.app") == TerminalTarget(bundleID: "com.googlecode.iterm2", name: "iTerm2"))
        #expect(TerminalTarget.resolve(bundleID: "io.example.CustomTerm", termProgram: nil) == TerminalTarget(bundleID: "io.example.CustomTerm", name: "CustomTerm"))
        #expect(TerminalTarget.resolve(bundleID: nil, termProgram: nil) == nil)
    }

    @Test func ledgerDeduplicatesDiffsAcrossPreAndPostToolEvents() {
        var ledger = AgentLedger()
        let delta = AgentHookEvent.DiffDelta(added: 10, removed: 3, file: "/repo/Sources/Foo.swift")
        _ = ledger.handle(AgentHookEvent(agent: .claude, sessionID: "s1", cwd: "/repo",
                                         kind: .toolStart(tool: "Edit", detail: "Foo.swift", toolUseID: "id-1", diff: delta)), now: t0)
        _ = ledger.handle(AgentHookEvent(agent: .claude, sessionID: "s1", cwd: "/repo",
                                         kind: .toolEnd(tool: "Edit", detail: "Foo.swift", toolUseID: "id-1", failed: false, diff: delta)),
                          now: t0.addingTimeInterval(1))
        #expect(ledger.sessions["s1"]?.diff == AgentDiffStats(added: 10, removed: 3, files: ["Foo.swift"]))
    }

    @Test func ledgerManagesFIFOApprovalQueueDisconnectAndFinish() {
        var ledger = AgentLedger()
        let e1 = ledger.handle(AgentHookEvent(agent: .claude, sessionID: "s1", cwd: "/work/alpha",
                                              kind: .permissionRequest(tool: "Bash", detail: "swift test", suggestionsJSON: nil)),
                               approvalRequestID: "req-1", now: t0)
        #expect(e1.contains(.sound(.approval)))
        #expect(ledger.pendingApprovalCount == 1)

        _ = ledger.handle(AgentHookEvent(agent: .copilot, sessionID: "s2", cwd: "/work/beta",
                                         kind: .permissionRequest(tool: "bash", detail: "rm -rf tmp", suggestionsJSON: nil)),
                          approvalRequestID: "req-2", now: t0.addingTimeInterval(1))
        #expect(ledger.pendingApprovalCount == 2)

        // Verify queue positions on activities.
        if let s1 = ledger.sessions["s1"], case .agent(let content) = ledger.activity(for: s1).content {
            #expect(content.pendingApproval?.queuePosition == 1)
            #expect(content.pendingApproval?.queueCount == 2)
            #expect(ledger.activity(for: s1).holdsPeek)
        } else {
            Issue.record("missing s1")
        }

        // Approving s1 sends replyApproval and advances s2 to 1 of 1.
        let approveEffects = ledger.perform(actionID: AgentActionID.allow, on: ActivityID("agent:s1"), now: t0.addingTimeInterval(2))
        #expect(approveEffects.contains(.replyApproval(requestID: "req-1", decision: .allow, wireFormat: .claude, suggestionsJSON: nil)))
        #expect(approveEffects.contains(.sound(.approve)))
        #expect(ledger.pendingApprovalCount == 1)
        if let s2 = ledger.sessions["s2"], case .agent(let content) = ledger.activity(for: s2).content {
            #expect(content.pendingApproval?.queuePosition == 1)
            #expect(content.pendingApproval?.queueCount == 1)
        }

        // Answering s2 in terminal closes its socket -> clientDisconnected clears approval.
        let discEffects = ledger.clientDisconnected(requestID: "req-2", now: t0.addingTimeInterval(3))
        #expect(ledger.pendingApprovalCount == 0)
        #expect(!discEffects.isEmpty)

        // Finishing s1 celebrates with Pip and expires on sweep.
        let doneEffects = ledger.handle(AgentHookEvent(agent: .claude, sessionID: "s1", kind: .stopped(message: "All tests pass")),
                                        now: t0.addingTimeInterval(4))
        #expect(doneEffects.contains(.sound(.agentDone)))
        #expect(doneEffects.contains(.companion(.agentFinished)))

        let sweepEffects = ledger.sweep(now: t0.addingTimeInterval(4 + AgentLedger.finishedLifetime + 1))
        #expect(sweepEffects.contains(.end(ActivityID("agent:s1"))))
        #expect(ledger.sessions["s1"] == nil)
    }

    @Test func dismissingWaitingSessionFallsBackToTerminal() {
        var ledger = AgentLedger()
        _ = ledger.handle(AgentHookEvent(agent: .antigravity, sessionID: "s1",
                                         kind: .permissionRequest(tool: "run_command", detail: "make app", suggestionsJSON: nil)),
                          approvalRequestID: "req-a", now: t0)
        let effects = ledger.dismiss(ActivityID("agent:s1"), now: t0.addingTimeInterval(1))
        #expect(effects.contains(.replyApproval(requestID: "req-a", decision: .fallbackToTerminal, wireFormat: .antigravity, suggestionsJSON: nil)))
        #expect(effects.contains(.end(ActivityID("agent:s1"))))
        #expect(ledger.sessions.isEmpty)
    }

    @Test func hookInstallerRoundTripsAllTargetsWithoutClobberingExistingConfig() throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-hook-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        // Pre-populate Claude settings with unrelated keys and an existing user hook.
        let claudeURL = AgentHookTarget.claude.configURL(home: tempHome)
        try FileManager.default.createDirectory(at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let initialClaude: [String: Any] = [
            "theme": "dark",
            "hooks": [
                "PreToolUse": [[
                    "matcher": "Bash",
                    "hooks": [["type": "command", "command": "/usr/local/bin/my-audit-hook"]],
                ]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: initialClaude, options: [.prettyPrinted]).write(to: claudeURL)

        let cliPath = "/Applications/Lilt.app/Contents/Helpers/lilt"
        for target in AgentHookTarget.allCases {
            #expect(!AgentHookInstaller.isInstalled(target, home: tempHome))
            try AgentHookInstaller.install(target, cliPath: cliPath, home: tempHome)
            #expect(AgentHookInstaller.isInstalled(target, home: tempHome))
            // Second install must remain idempotent.
            try AgentHookInstaller.install(target, cliPath: cliPath, home: tempHome)
            #expect(AgentHookInstaller.isInstalled(target, home: tempHome))
        }

        // Verify Claude preserved theme + existing user hook and did not duplicate Lilt hook.
        let claudeAfterInstall = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: claudeURL)) as? [String: Any]
        )
        #expect(claudeAfterInstall["theme"] as? String == "dark")
        let hooks = try #require(claudeAfterInstall["hooks"] as? [String: Any])
        let preTool = try #require(hooks["PreToolUse"] as? [[String: Any]])
        #expect(preTool.count == 2)

        // Uninstall all targets and confirm existing Claude config stays intact.
        for target in AgentHookTarget.allCases {
            try AgentHookInstaller.uninstall(target, home: tempHome)
            #expect(!AgentHookInstaller.isInstalled(target, home: tempHome))
        }
        let claudeAfterUninstall = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: claudeURL)) as? [String: Any]
        )
        #expect(claudeAfterUninstall["theme"] as? String == "dark")
        let remainingHooks = try #require(claudeAfterUninstall["hooks"] as? [String: Any])
        let remainingPreTool = try #require(remainingHooks["PreToolUse"] as? [[String: Any]])
        #expect(remainingPreTool.count == 1)
    }
}
