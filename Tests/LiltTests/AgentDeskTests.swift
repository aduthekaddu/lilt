import AppKit
@testable import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// The text field on the agents' page: what is typed is never lost, and goes only where the user saw it go.
@MainActor
@Suite("Writing to an agent on its page")
struct AgentDeskTests {
    /// An open island with the agents' page, drawn in a panel that can have the keyboard.
    @MainActor
    private final class Rig {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let host: ActivityHost
        let actions = IslandActions()
        let window: NSWindow
        var ledger = AgentLedger()
        var told: [(AgentRemark, AgentSessionKey, String?)] = []

        private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

        init() {
            controller.watchClicks = { _ in nil }
            host = ActivityHost(controller: controller)
            window = Panel(contentRect: NSRect(x: -30000, y: -30000, width: 800, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            actions.tellAgent = { [weak self] in self?.told.append(($0, $1, $2)) }
            window.contentView = NSHostingView(rootView: IslandEnvironment(state: controller.state, actions: actions, artwork: ArtworkProvider()) { [controller] in controller.send($0) })
            window.alphaValue = 0
            window.orderFrontRegardless()
        }

        func close() { window.orderOut(nil); window.contentView = nil }

        func hook(_ payload: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: ["agent": "claude", "cwd": "/p/lilt", "payload": payload.merging(["session_id": "s"]) { $1 }]),
                  let event = AgentHookProtocol.parse(data: data) else { return }
            for effect in ledger.reduce(.hook(event, requestID: "ask", isInFront: false), now: Date()) {
                if case .publish(let activity, let alert) = effect { host.upsert(activity, alert: alert) }
            }
        }

        func open() {
            controller.send(.dismissPeek)
            controller.send(.command(.expand))
            controller.send(.selectPage(.activity(AgentLedger.activityID)))
        }

        var desk: AgentDesk { controller.state.agentDesk }
        var session: AgentSession { ledger.sessions[0] }
        var field: NSTextView? { window.firstResponder as? NSTextView }

        func press(_ key: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                      characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            field?.interpretKeyEvents([event])
        }
    }

    private static let prompt: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt": "Go"]
    private static let ask: [String: Any] = ["hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "npm install"]]

    /// The field grows row by row up to three. A longer text scrolls by whole rows, and the row with the caret is always there.
    @Test func theFieldShowsWholeRowsAndTheCaret() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        let agent = try #require(rig.controller.model.agentToTypeTo)
        rig.desk.type("a", to: agent)
        #expect(await until(looks: 200) { rig.field?.string == "a" })
        for (words, rows) in [("a", 1), ("a\nb", 2), ("a\n", 2), (String(repeating: "Say what to do instead, please. ", count: 7), 3), ("a\nb\nc\nd\ne\nf", 3), ("a", 1)] {
            rig.desk.change(words, for: agent)
            func shown() throws -> (rows: CGFloat, caret: Bool) {
                let text = try #require(rig.field), clip = try #require(text.enclosingScrollView?.contentView), row = AgentReplyField.rowHeight(text.font?.pointSize ?? 1)
                let caret = text.convert(try #require(text.window).convertFromScreen(text.firstRect(forCharacterRange: text.selectedRange(), actualRange: nil)), from: nil)
                return (clip.bounds.height / row, clip.bounds.insetBy(dx: -1, dy: -1).contains(NSRect(x: caret.minX, y: caret.minY, width: 0, height: caret.height)))
            }
            #expect(await until(looks: 200) { rig.field?.string == words && (try? shown().rows).map { abs($0 - CGFloat(rows)) < 0.01 } == true }, "\(words)")
            let isInSight = try shown().caret
            #expect(isInSight, "\(words)")
        }
    }

    @Test func typingOnThePageOpensTheFieldWithEveryLetter() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        #expect(rig.controller.model.agentToTypeTo == nil)
        rig.open()
        let agent = try #require(rig.controller.model.agentToTypeTo)
        for letter in ["u", "s", "e"] { rig.desk.type(letter, to: agent) }
        #expect(await until(looks: 200) { rig.field?.string == "use" })
        // The field has the keys now, and the island stays open while it does.
        #expect(rig.controller.model.isEditing && rig.controller.model.agentToTypeTo == nil)
        try rig.press(" ", code: 49)
        try rig.press("1", code: 18)
        #expect(rig.desk.draft(for: agent.key).words == "use 1")
        try rig.press("\r", code: 36)
        #expect(rig.told.map(\.0) == [AgentRemark("use 1")] && rig.told[0].2 == nil)
        #expect(await until(looks: 200) { rig.field == nil && !rig.controller.model.isEditing })
        #expect(rig.desk.writingTo == nil && rig.desk.draft(for: agent.key) == AgentDesk.Draft())
    }

    @Test func escapeKeepsTheWordsForTheNextTime() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        rig.desk.type("later", to: rig.session)
        #expect(await until(looks: 200) { rig.field?.string == "later" })
        try rig.press("\u{1B}", code: 53)
        #expect(await until(looks: 200) { rig.field == nil })
        #expect(rig.told.isEmpty && rig.controller.model.isExpanded)
        rig.controller.send(.command(.collapse))
        rig.open()
        rig.desk.write(to: rig.session)
        #expect(await until(looks: 200) { rig.field?.string == "later" })
    }

    /// A request that comes while the user types is not what the words are for.
    @Test func theWordsAnswerWhatWasThereWhenTheUserBegan() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        rig.desk.type("add a test", to: rig.session)
        #expect(await until(looks: 200) { rig.field != nil })
        rig.hook(Self.ask)
        #expect(await until(looks: 200) { rig.session.request != nil })
        try rig.press("\r", code: 36)
        #expect(rig.told.count == 1 && rig.told[0].2 == nil)

        rig.desk.type("use pnpm", to: rig.session)
        #expect(await until(looks: 200) { rig.field?.string == "use pnpm" })
        try rig.press("\r", code: 36)
        #expect(rig.told.count == 2 && rig.told[1].2 == "ask")
    }

    /// Closing the field in between changes nothing. Only words written anew are for what the agent asks now.
    @Test func aNoteThatWasKeptIsNoAnswerLater() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        rig.desk.type("add a test", to: rig.session)
        rig.desk.stopWriting()
        rig.hook(Self.ask)
        #expect(rig.session.request != nil)
        rig.desk.write(to: rig.session)
        #expect(rig.desk.answering == nil && rig.desk.draft(for: rig.session.key).words == "add a test")
        // Nor does a press on a line of what it asks.
        rig.desk.write(to: rig.session, about: AgentRemark.Line(file: "a.swift", number: 1, text: "a"))
        #expect(rig.desk.answering == nil)
        rig.desk.forgetLine(for: rig.session.key)
        let kept = try #require(rig.desk.take(for: rig.session.key))
        #expect(kept.remark == AgentRemark("add a test") && kept.answering == nil)

        rig.desk.type("a", to: rig.session)
        #expect(rig.desk.answering == "ask")
        rig.desk.stopWriting()
        rig.desk.write(to: rig.session)
        #expect(rig.desk.take(for: rig.session.key)?.answering == "ask")
    }

    @Test func nothingIsNotSent() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        rig.desk.write(to: rig.session)
        #expect(await until(looks: 200) { rig.field != nil })
        try rig.press("\r", code: 36)
        #expect(rig.told.isEmpty && rig.desk.writingTo != nil)
    }

    @Test func aListGivesWayToWhatTheAgentAsks() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(["hook_event_name": "PreToolUse", "tool_name": "TodoWrite", "tool_input": ["todos": [["content": "One", "status": "pending"]]]])
        rig.open()
        rig.desk.toggle(.tasks, of: rig.session.key)
        #expect(rig.desk.list(of: rig.session.key) == .tasks)
        try await Task.sleep(for: .milliseconds(100))
        rig.hook(Self.ask)
        #expect(await until(looks: 200) { rig.desk.list(of: rig.session.key) == nil })
    }

    /// Requests are measured before they are drawn (`AgentPeek.rowsNeeded`), so the colours must not change a letter's width.
    @Test func colouredCodeIsAsWideAsPlainCode() {
        let text = "echo ok # ; rm -rf ~"
        let asked = Text(code: text, of: "a.sh", as: .asked), plain = Text(verbatim: text)
        func width(_ view: Text) -> CGFloat { NSHostingView(rootView: view.font(.system(size: 11, design: .monospaced)).fixedSize()).fittingSize.width }
        #expect(width(asked) == width(plain))
    }
}
