import Foundation
import Testing
@testable import LiltCore

/// `lilt agent` as a script runs it, in a home folder of its own (`--home`). It needs no running Lilt.
@Suite("lilt agent")
struct AgentCommandBoundaryTests {
    private static let own = "{\n  \"model\": \"opus\",\n  \"apiKey\": \"sk-secret\"\n}\n"

    private func withHome(_ body: (_ home: URL, _ file: URL, _ lilt: ([String]) throws -> BoundedProcess.Output) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-agent-\(UUID().uuidString)")
        let file = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(Self.own.utf8).write(to: file)
        // The executable has another name here than in the app, and Lilt knows its own hooks by that name.
        try body(home, file) { arguments in
            let cli = arguments.first == "install" || arguments.first == "status" ? ["--cli", "/Applications/Lilt.app/Contents/Helpers/lilt"] : []
            return try CommandBoundaryTests.run(["agent"] + arguments + cli + ["--home", home.path], pid: nil)
        }
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func aDryRunShowsTheChangeAndMakesNone() throws {
        try withHome { home, file, lilt in
            let look = try lilt(["install", "claude", "--dry-run"]), shown = text(look.standardOutput)
            #expect(look.status == 0)
            #expect(shown.contains("~/.claude/settings.json") && shown.contains("+ ") && shown.contains("hook --agent claude"))
            #expect(!shown.contains("sk-secret"))
            #expect(try Data(contentsOf: file) == Data(Self.own.utf8))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Library").path))
        }
    }

    @Test func restorePutsTheFileBack() throws {
        try withHome { (_, file, lilt) throws in
            #expect(try lilt(["restore", "claude"]).status == 1)
            #expect(try lilt(["install", "claude"]).status == 0)
            #expect(try text(lilt(["status"]).standardOutput).contains("claude\tconnected\t"))
            #expect(try Data(contentsOf: file) != Data(Self.own.utf8))
            // A script that runs twice does not put Lilt back in.
            for _ in 0..<2 {
                #expect(try lilt(["restore", "claude"]).status == 0)
                #expect(try Data(contentsOf: file) == Data(Self.own.utf8))
            }
        }
    }

    @Test func restoreDoesNotUndoWhatSomeoneElseWroteUnlessForced() throws {
        try withHome { _, file, lilt in
            #expect(try lilt(["install", "claude"]).status == 0)
            let changed = Data(text(try Data(contentsOf: file)).replacingOccurrences(of: "opus", with: "haiku").utf8)
            try changed.write(to: file)
            let refused = try lilt(["restore", "claude"])
            #expect(refused.status == 1)
            #expect(refused.errorText.contains("haiku") && refused.errorText.contains("--force"))
            #expect(try Data(contentsOf: file) == changed)
            #expect(try lilt(["restore", "claude", "--force"]).status == 0)
            #expect(try Data(contentsOf: file) == Data(Self.own.utf8))
        }
    }

    @Test func restoreNeedsForceWhenALinkLeadsToAnotherFileWithTheSameContents() throws {
        try withHome { home, file, lilt in
            let files = FileManager.default
            let first = home.appendingPathComponent("first.json"), second = home.appendingPathComponent("second.json")
            try files.moveItem(at: file, to: first)
            try files.createSymbolicLink(at: file, withDestinationURL: first)
            #expect(try lilt(["install", "claude"]).status == 0)
            let connected = try Data(contentsOf: first)
            try files.copyItem(at: first, to: second)
            try files.removeItem(at: file)
            try files.createSymbolicLink(at: file, withDestinationURL: second)
            let refused = try lilt(["restore", "claude"])
            #expect(refused.status == 1)
            #expect(refused.errorText.contains("second.json") && refused.errorText.contains("--force"))
            #expect(try Data(contentsOf: second) == connected)
            #expect(try lilt(["restore", "claude", "--force"]).status == 0)
            #expect(try Data(contentsOf: second) == Data(Self.own.utf8))
            #expect(try Data(contentsOf: first) == connected)
        }
    }

    @Test func oneFileInTheWayDoesNotKeepTheOthersWaiting() throws {
        try withHome { home, file, lilt in
            try Data("{ // mine\n}".utf8).write(to: file)
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
            let all = try lilt(["install", "all"])
            #expect(all.status == 1)
            #expect(all.errorText.contains("Claude Code") && text(all.standardOutput).contains("Cursor: connected"))
            #expect(text(try Data(contentsOf: file)) == "{ // mine\n}")
        }
    }

    @Test func aWrongCommandIsRefused() throws {
        try withHome { (_, _, lilt) throws in
            for arguments in [["install"], ["install", "nobody"], ["forget", "claude"], ["install", "claude", "--force"], ["status", "--dry-run"]] {
                #expect(try lilt(arguments).status == 2, "\(arguments)")
            }
        }
    }
}
