import Foundation
import LiltCore
import Testing
@testable import Lilt

/// The AI Agents page's side of the settings files: what a press does, and what it only shows.
@MainActor
@Suite("Connecting agents in Settings")
struct AgentConnectionsTests {
    private static let own = "{\n  \"model\": \"opus\"\n}\n"

    @MainActor
    private final class Rig {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-page-\(UUID().uuidString)")
        let file: URL
        let page: AgentConnections

        init() throws {
            file = home.appendingPathComponent(AgentHookTarget.claude.configPath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(AgentConnectionsTests.own.utf8).write(to: file)
            page = AgentConnections(home: home, cliPath: "/Applications/Lilt.app/Contents/Helpers/lilt")
            page.refresh()
        }

        var text: String { get throws { try String(contentsOf: file, encoding: .utf8) } }
        func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
        func clean() { try? FileManager.default.removeItem(at: home) }
    }

    @Test func connectingShowsTheChangeFirstAndOnePressUndoesIt() throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.page.connect(.claude)
        #expect(rig.page.review?.change.preview.counts.added ?? 0 > 0)
        #expect(try rig.text == Self.own)
        rig.page.confirm()
        #expect(rig.page.review == nil && rig.page.status[.claude] == .current)
        let copy = try #require(rig.page.copies[.claude]?.first)
        #expect(rig.page.notice == .done("Claude Code is connected.", undo: .init(target: .claude, copy: copy)))
        rig.page.undo(.claude)
        #expect(rig.page.review == nil && rig.page.status[.claude] == .absent)
        #expect(try rig.text == Self.own)
    }

    @Test(arguments: [AgentSettingsEdit.disconnect, .readLimits(true, cliPath: "lilt")])
    func undoStillOffersItsOwnCopyAfterAnotherChange(_ later: AgentSettingsEdit) throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.page.connect(.claude)
        rig.page.confirm()
        let original = try #require(rig.page.copies[.claude]?.first)
        try AgentHookInstaller.apply(AgentHookInstaller.change(.claude, later, home: rig.home), home: rig.home)
        let theirs = try rig.text
        rig.page.refresh()
        rig.page.undo(.claude)
        let review = try #require(rig.page.review)
        #expect(review.undoesMore && review.change.edit == .restore(original))
        #expect(try rig.text == theirs)
        #expect(rig.page.copies[.claude]?.count == 2)
    }

    @Test func undoShowsWhatElseItWouldTake() throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.page.connect(.claude)
        rig.page.confirm()
        let theirs = try rig.text.replacingOccurrences(of: "opus", with: "haiku")
        try rig.write(theirs)
        rig.page.undo(.claude)
        #expect(rig.page.review?.undoesMore == true)
        #expect(try rig.text == theirs)
        rig.page.confirm()
        #expect(try rig.text == Self.own)
    }

    /// Only the newest copy is one press away. An older one can hold less than the user has written since.
    @Test func anOlderCopyIsShownFirst() throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.page.connect(.claude)
        rig.page.confirm()
        rig.page.disconnect(.claude)
        rig.page.confirm()
        let oldest = try #require(rig.page.copies[.claude]?.last), before = try rig.text
        rig.page.connect(.claude)
        rig.page.confirm()
        rig.page.putBack(oldest, of: .claude)
        #expect(rig.page.review != nil)
        #expect(try rig.text != before)
    }

    @Test func aFileThatChangesUnderTheSheetIsShownAgain() throws {
        let rig = try Rig()
        defer { rig.clean() }
        rig.page.connect(.claude)
        let theirs = "{\n  \"model\": \"haiku\"\n}\n"
        try rig.write(theirs)
        let first = try #require(rig.page.review?.id)
        rig.page.confirm()
        #expect(try rig.text == theirs)
        let again = try #require(rig.page.review)
        #expect(again.id != first && again.isNew && again.change.changesSomething)
        rig.page.confirm()
        #expect(try rig.text.contains("haiku") && rig.page.status[.claude] == .current)
    }

    @Test func aFileThatCannotBeChangedSaysWhy() throws {
        let rig = try Rig()
        defer { rig.clean() }
        try rig.write("{ // mine\n}")
        rig.page.connect(.claude)
        #expect(rig.page.review == nil)
        guard case .problem(let text) = rig.page.notice else { Issue.record("no word about it"); return }
        #expect(text.contains("left it alone"))
    }
}
