import Foundation
import Testing
@testable import LiltCore

@Suite("Connecting agents to Lilt")
struct AgentHookInstallerTests {
    private let cli = "/Applications/My Apps/Lilt.app/Contents/Helpers/lilt"

    private func withHome(_ body: (URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try body(home)
    }

    private func write(_ text: String, _ target: AgentHookTarget, _ home: URL) throws -> URL {
        let file = home.appendingPathComponent(target.configPath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func apply(_ edit: AgentSettingsEdit, to target: AgentHookTarget, _ home: URL) throws {
        try AgentHookInstaller.apply(AgentHookInstaller.change(target, edit, home: home), home: home)
    }

    private func root(_ file: URL) throws -> NSDictionary { try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary) }

    /// The path has a space, so it is quoted in the settings. Lilt must still know its own entry.
    @Test(arguments: AgentHookTarget.allCases) func anAgentIsConnectedOnceAndLeftClean(target: AgentHookTarget) throws {
        try withHome { home in
            #expect(AgentHookInstaller.status(target, cliPath: cli, home: home) == .absent)
            try apply(.connect(cliPath: cli), to: target, home)
            let file = home.appendingPathComponent(target.configPath), first = try Data(contentsOf: file)
            #expect(AgentHookInstaller.status(target, cliPath: cli, home: home) == .current)
            try apply(.connect(cliPath: cli), to: target, home)
            #expect(try Data(contentsOf: file) == first)
            if target != .opencode { #expect(AgentHookInstaller.status(target, cliPath: "/elsewhere/lilt", home: home) == .outdated) }
            try apply(.disconnect, to: target, home)
            #expect(AgentHookInstaller.status(target, cliPath: cli, home: home) == .absent)
        }
    }

    @Test(arguments: [AgentHookTarget.claude, .codex, .gemini, .cursor, .antigravity, .copilot])
    func theUsersOwnSettingsStay(target: AgentHookTarget) throws {
        let own = target == .antigravity
            ? #"{"guard":{"PreToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":"lint.sh"}]}]}}"#
            : #"{"model":"x","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say lilt hook done"}]}],"Empty":[]}}"#
        try withHome { home in
            let file = try write(own, target, home), before = try root(file)
            try apply(.connect(cliPath: cli), to: target, home)
            #expect(try root(file) != before)
            try apply(.disconnect, to: target, home)
            let after = try root(file).mutableCopy() as! NSMutableDictionary
            if target == .cursor || target == .copilot { after.removeObject(forKey: "version") }
            #expect(after == before)
        }
    }

    @Test(arguments: [
        (AgentHookTarget.claude, "Stop", "lilt hook --agent claude && ./record-event"),
        (.codex, "Stop", "'/My Apps/lilt' hook --agent codex > events"),
        (.cursor, "stop", "./record-event; lilt hook --agent cursor"),
        (.copilot, "Stop", "lilt hook --agent copilot | tee events"),
        (.antigravity, "Stop", "lilt hook --agent agy; ./record-event"),
    ])
    func aSharedCommandStaysAndReportsOnlyOnce(target: AgentHookTarget, event: String, command: String) throws {
        try withHome { home in
            let key = target == .antigravity ? "lilt" : "hooks"
            let field = target == .copilot ? "bash" : "command"
            let entry = #"{"\#(field)":"\#(command)"}"#
            let group = target == .claude || target == .codex ? #"{"hooks":[\#(entry)]}"# : entry
            let file = try write(#"{"\#(key)":{"\#(event)":[\#(group)]}}"#, target, home)
            for edit in [AgentSettingsEdit.connect(cliPath: cli), .connect(cliPath: "/new/lilt"), .disconnect] {
                try apply(edit, to: target, home)
                let hooks = try #require(try root(file)[key] as? [String: [Any]])
                #expect(hooks[event]?.count == 1)
                #expect(try String(contentsOf: file, encoding: .utf8).contains(group))
                if edit == .disconnect {
                    #expect(hooks.count == 1)
                } else {
                    #expect(hooks.count > 1)
                }
            }
        }
    }

    /// Lilt's own hook hears of all tools. The user's command beside it, for one tool, must not take its place.
    @Test func aSharedCommandForOneToolKeepsLiltsOwnHook() throws {
        try withHome { home in
            let own = #"{"matcher":"Bash","hooks":[{"type":"command","command":"lilt hook --agent claude && ./record"}]}"#
            let file = try write(#"{"hooks":{"PreToolUse":[\#(own)]}}"#, .claude, home)
            for path in [cli, "/new/lilt", cli] {
                try apply(.connect(cliPath: path), to: .claude, home)
                let hooks = try #require(try root(file)["hooks"] as? [String: [[String: Any]]])
                #expect(hooks["PreToolUse"]?.map { $0["matcher"] as? String } == ["Bash", "*"])
                #expect(AgentHookInstaller.status(.claude, cliPath: path, home: home) == .current)
            }
            try apply(.disconnect, to: .claude, home)
            #expect(try String(contentsOf: file, encoding: .utf8).contains(own))
            #expect(AgentHookInstaller.status(.claude, cliPath: cli, home: home) == .absent)
        }
    }

    @Test func anAgentWhoseOwnCommandsReportEverythingIsConnected() throws {
        try withHome { home in
            let hooks = AgentHookInstaller.events(.claude).map { #""\#($0)":[{"hooks":[{"type":"command","command":"lilt hook --agent claude && ./record"}]}]"# }
            _ = try write("{\"hooks\":{\(hooks.joined(separator: ","))}}", .claude, home)
            #expect(AgentHookInstaller.status(.claude, cliPath: cli, home: home) == .current)
        }
    }

    @Test func aCommandInDoubleQuotesIsLiltsToo() {
        #expect(AgentHookInstaller.hookTarget(#""/Applications/My Lilt.app/Contents/Helpers/lilt" hook --agent claude"#) == .claude)
        #expect(AgentHookInstaller.hookTarget(#""$(rm x)/lilt" hook --agent claude"#) == nil)
    }

    @Test func eachAgentGetsItsOwnUnits() throws {
        func timeout(_ target: AgentHookTarget, _ event: String) -> Int? {
            let hooks = AgentHookInstaller.installed(target, in: [:], command: "lilt hook")["hooks"] as? [String: [[String: Any]]]
            return (hooks?[event]?.first?["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int
        }
        #expect(timeout(.gemini, "BeforeTool") == 5000)
        #expect(timeout(.claude, "PreToolUse") == 5)
        #expect(timeout(.claude, "PermissionRequest") == AgentHookInstaller.patience)
        #expect(try #require(timeout(.codex, "Interrupt")) <= 3)
    }

    @Test func antigravityHooksHaveANameAndTheOldOnesGo() throws {
        try withHome { home in
            let old = #"{"Stop":[{"type":"command","command":"/x/lilt hook --agent agy","timeout":10}],"PreToolUse":[{"type":"command","command":"/x/lilt hook --agent agy"},{"type":"command","command":"mine"}]}"#
            let file = try write(old, .antigravity, home)
            #expect(AgentHookInstaller.status(.antigravity, cliPath: cli, home: home) == .outdated)
            try apply(.connect(cliPath: cli), to: .antigravity, home)
            let new = try root(file)
            #expect(new["Stop"] == nil)
            #expect((new["PreToolUse"] as? [[String: Any]])?.count == 1)
            #expect((new["lilt"] as? [String: Any])?.keys.sorted() == ["PostToolUse", "PreInvocation", "PreToolUse", "Stop"])
        }
    }

    @Test func aFileThatIsNoJSONIsLeftAlone() throws {
        try withHome { home in
            let file = try write("{ // a comment\n}", .claude, home), before = try Data(contentsOf: file)
            #expect(throws: AgentHookInstaller.InstallError.invalidJSON(file.path)) { try apply(.connect(cliPath: cli), to: .claude, home) }
            #expect(try Data(contentsOf: file) == before)
        }
    }

    @Test func linksAndPermissionsOfTheFileStay() throws {
        try withHome { home in
            let real = home.appendingPathComponent("dotfiles.json"), link = home.appendingPathComponent(".claude/settings.json")
            try Data("{}".utf8).write(to: real)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            try apply(.connect(cliPath: cli), to: .claude, home)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
            #expect(try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int == 0o600)
            #expect(try root(real)["hooks"] != nil)
        }
    }

    @Test(arguments: [
        ("'/A B/lilt' hook --agent claude", [.claude]), ("/x/lilt hook", [.claude]), ("lilt hook --agent claude-code", [.claude]), ("lilt hook --agent x", []),
        ("say lilt hook done", []), ("mylilt hook", []), ("lilt push x", []),
        ("date; lilt hook --socket /tmp/a --agent codex", [.codex]), ("lilt hook --agent 'codex' 2>/dev/null", [.codex]), (#"lilt hook --agent "agy""#, [.antigravity]),
        ("lilt hook 2>&1 --agent codex", [.codex]), ("lilt hook &>/dev/null --agent codex & date", [.codex]), ("lilt hook & date --agent codex", [.claude]),
        ("'/A B/lilt' hook --agent claude; '/A B/lilt' hook --agent codex", [.claude, .codex]), (#"'/It'\''s/lilt' hook --agent codex | cat"#, [.codex]),
    ] as [(String, [AgentHookTarget])])
    func aHookCountsForTheAgentItNames(command: String, agents: [AgentHookTarget]) {
        #expect(AgentHookTarget.allCases.filter { AgentHookInstaller.isLilt(["command": command], for: $0) } == agents)
    }

    /// Claude's settings can hold a hook that speaks for Codex. What Claude does is then not reported as Claude's.
    @Test func aHookForAnotherAgentDoesNotCount() throws {
        try withHome { home in
            let hooks = AgentHookInstaller.events(.claude).map { #""\#($0)":[{"hooks":[{"type":"command","command":"date; /x/lilt hook --agent codex"}]}]"# }
            let file = try write("{\"hooks\":{\(hooks.joined(separator: ","))}}", .claude, home)
            #expect(AgentHookInstaller.status(.claude, cliPath: cli, home: home) == .absent)
            try apply(.connect(cliPath: cli), to: .claude, home)
            #expect(AgentHookInstaller.status(.claude, cliPath: cli, home: home) == .current)
            let commands = try #require((root(file)["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]).compactMap { ($0["hooks"] as? [[String: Any]])?.first?["command"] as? String }
            #expect(commands == ["date; /x/lilt hook --agent codex", AgentHookInstaller.command(.claude, cliPath: cli)])
        }
    }

    /// Anyone can create a file in /tmp, so the socket must never be there.
    @Test func theSocketIsInAFolderOfTheUser() {
        let long = URL(fileURLWithPath: "/Users/" + String(repeating: "x", count: 90))
        let path = AgentHookInstaller.socketPath(home: long, environment: [:])
        #expect(path.utf8.count < 104 && !path.hasPrefix("/tmp/"))
        #expect(path.hasPrefix("/var/folders/"))
        #expect(AgentHookInstaller.socketPath(home: URL(fileURLWithPath: "/Users/a"), environment: [:]) == "/Users/a/Library/Application Support/Lilt/lilt.sock")
    }

    @Test(arguments: [#"{"statusLine":{"type":"command","command":"~/bin/line --it's 'x y'","padding":1}}"#, #"{"model":"x"}"#])
    func theUsersStatusLineGoesOnBehindLilts(own: String) throws {
        try withHome { home in
            let file = try write(own, .claude, home), before = try root(file)
            try apply(.readLimits(true, cliPath: cli), to: .claude, home)
            let once = try root(file)
            #expect(AgentHookInstaller.readsLimits(home: home) && once != before)
            try apply(.readLimits(true, cliPath: cli), to: .claude, home)
            #expect(try root(file) == once)
            try apply(.readLimits(false, cliPath: cli), to: .claude, home)
            #expect(try root(file) == before && !AgentHookInstaller.readsLimits(home: home))
        }
    }
}
