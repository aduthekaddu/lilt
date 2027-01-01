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

        func hook(_ payload: [String: Any], session: String = "s") {
            guard let data = try? JSONSerialization.data(withJSONObject: ["agent": "claude", "cwd": "/p/lilt", "payload": payload.merging(["session_id": session]) { $1 }]),
                  let event = AgentHookProtocol.parse(data: data) else { return }
            for effect in ledger.reduce(.hook(event, requestID: session == "s" ? "ask" : "ask-\(session)", isInFront: false), now: Date()) {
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

    /// The card above gives up the room. The page does not move, and nothing leaves the island.
    @Test func aLongNoteGrowsUpwards() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.hook(["hook_event_name": "PreToolUse", "tool_name": "Edit", "tool_input": ["file_path": "/p/lilt/a.swift", "old_string": "a\nb\nc\nd\ne\nf", "new_string": "a\nB\nC\nD\nE\nf"]])
        rig.open()
        rig.desk.write(to: rig.session, about: AgentRemark.Line(file: "a.swift", number: nil, text: "E"))
        #expect(await until(looks: 200) { rig.field != nil })
        func place() -> NSRect? { rig.field?.enclosingScrollView.map { $0.convert($0.bounds, to: nil) } }
        try await Task.sleep(for: .milliseconds(600))
        let short = try #require(place())
        rig.desk.change(String(repeating: "Say what to do instead, please. ", count: 7), for: rig.session)
        #expect(await until(looks: 200) { place().map { abs($0.height - 3 * short.height) < 1 && abs($0.minY - short.minY) < 1 } == true }, "\(short) became \(String(describing: place()))")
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

    /// An input method, as for Japanese, or an accent key makes one letter of several keys. So the field gets those keys themselves.
    @Test func keysThatAreOnlyPartOfALetterGoThroughTheField() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        let agent = try #require(rig.controller.model.agentToTypeTo)
        func key(_ letter: String, _ code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: rig.window.windowNumber, context: nil,
                                          characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
        }
        rig.desk.type("k", key: try key("k", 40), isPart: true, to: agent)
        #expect(rig.desk.draft(for: agent.key).words.isEmpty)
        // It waits behind the first one, so the two stay in order.
        rig.desk.type("a", key: try key("a", 0), to: agent)
        #expect(await until(looks: 200) { rig.field?.string == "ka" && rig.desk.draft(for: agent.key).words == "ka" })
        #expect(rig.desk.takeKeys().isEmpty)
        rig.desk.stopWriting()
        rig.desk.type("k", key: try key("k", 40), isPart: true, to: agent)
        rig.desk.stopWriting()
        #expect(rig.desk.takeKeys().isEmpty, "a field that closes again leaves no keys for the next one")
    }

    /// When an agent leaves the page by itself, the rest of a word is for nobody. A page the user goes to takes their keys at once.
    @Test func thePageTheUserChoseTakesItsKeysAtOnce() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        rig.desk.type("later", to: rig.session)
        #expect(rig.desk.isMidWord(besides: nil))
        rig.controller.send(.selectPage(.home))
        #expect(rig.controller.model.expansion.page == .home && !rig.desk.isMidWord(besides: nil))
        rig.controller.send(.selectPage(.activity(AgentLedger.activityID)))
        rig.desk.type("s", to: rig.session)
        rig.controller.send(.stepPage(forward: true))
        #expect(rig.controller.model.expansion.page == .home && !rig.desk.isMidWord(besides: nil))
        rig.controller.send(.selectPage(.activity(AgentLedger.activityID)))
        rig.desk.type("s", to: rig.session)
        rig.controller.send(.openLine)
        #expect(rig.controller.model.expansion.page == .line && !rig.desk.isMidWord(besides: nil))
    }

    @Test func escapeRevealsNewButtonsEvenWhenTheRequestCameEarlier() async throws {
        let rig = Rig()
        defer { rig.close() }
        var now: TimeInterval = 100
        rig.host.uptime = { now }
        rig.hook(Self.prompt)
        rig.open()
        rig.desk.type("later", to: rig.session)
        #expect(await until(looks: 200) { rig.field != nil && rig.controller.model.isEditing })
        rig.hook(Self.ask)
        now += 2
        try rig.press("\u{1B}", code: 53)
        #expect(await until(looks: 200) { rig.desk.writingTo == nil && !rig.controller.model.isEditing })
        #expect(!rig.host.canAnswer(AgentLedger.activityID))
        now += 0.5
        #expect(rig.host.canAnswer(AgentLedger.activityID))
    }

    /// Two agents are on the page. The buttons of the second were behind its field, and nobody has read what they answer.
    @Test func closingTheFieldOfAnAgentThatIsNotInFrontRevealsNewButtonsToo() throws {
        let rig = Rig()
        defer { rig.close() }
        var now: TimeInterval = 100
        rig.host.uptime = { now }
        rig.hook(Self.ask)
        rig.hook(Self.prompt, session: "t")
        rig.open()
        rig.desk.write(to: try #require(rig.ledger.sessions.first { $0.key.id == "t" }))
        rig.hook(Self.ask, session: "t")
        #expect(rig.ledger.board?.front.key.id == "s")
        now += 2
        #expect(rig.host.canAnswer(AgentLedger.activityID))
        rig.desk.stopWriting()
        #expect(!rig.host.canAnswer(AgentLedger.activityID))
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

    /// A pinned island is there again after the Mac slept. So are the words, but the keys may be for another app by then.
    @Test func aSleepClosesTheFieldAndKeepsTheWords() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        rig.controller.send(.command(.pin))
        let agent = try #require(rig.controller.model.agentToTypeTo)
        rig.desk.type("half a note", to: agent)
        #expect(await until(looks: 200) { rig.field?.string == "half a note" && rig.controller.model.isEditing })
        rig.controller.send(.suppress(.asleep, true))
        #expect(await until(looks: 200) { rig.desk.writingTo == nil && !rig.controller.model.isEditing })
        rig.controller.send(.suppress(.asleep, false))
        #expect(rig.controller.model.agentToTypeTo?.key == agent.key)
        #expect(!(await until(looks: 20) { rig.field != nil || rig.controller.model.isEditing }))
        #expect(rig.desk.draft(for: agent.key).words == "half a note")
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

    /// Claude would not read all of it, so it stays in the field, which says how much is too much.
    @Test func aTextThatIsTooLongIsKept() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.hook(Self.prompt)
        rig.open()
        let words = String(repeating: "a", count: AgentRemark.maximumLetters + 1)
        rig.desk.type(words, to: rig.session)
        #expect(await until(looks: 200) { rig.field?.string == words })
        try rig.press("\r", code: 36)
        #expect(rig.told.isEmpty && rig.desk.draft(for: rig.session.key).words == words && rig.desk.writingTo != nil)
        rig.desk.change(String(words.dropLast()), for: rig.session)
        #expect(await until(looks: 200) { rig.field?.string.count == words.count - 1 })
        try rig.press("\r", code: 36)
        #expect(rig.told.count == 1)
    }

    /// The agent the user writes to is gone, and another one's buttons are there. The rest of the word presses none of them.
    @Test func theRestOfAWordIsNotForTheNextAgent() {
        let desk = AgentDesk(), other = AgentSessionKey(agent: .codex, id: "2")
        var ledger = AgentLedger(), now = 10.0
        desk.uptime = { now }
        _ = ledger.reduce(.hook(AgentHookEvent(key: .init(agent: .claude, id: "1"), kind: .prompt("Go")), requestID: nil, isInFront: false), now: Date())
        let agent = ledger.sessions[0]
        #expect(!desk.isMidWord(besides: other))
        desk.type("u", to: agent)
        #expect(!desk.isMidWord(besides: agent.key) && desk.isMidWord(besides: other) && desk.isMidWord(besides: nil))
        for _ in 0..<5 {
            now += 0.5
            #expect(desk.isMidWord(besides: other), "the user types on")
        }
        now += 1
        #expect(!desk.isMidWord(besides: other))
        desk.change("use", for: agent)
        #expect(desk.isMidWord(besides: other))
        #expect(desk.take(for: agent.key) != nil)
        #expect(!desk.isMidWord(besides: other), "the words are sent, so the next key is a new one")
    }

    /// On a French keyboard the key of `2` writes é, and on a German one the key of `[` writes ü.
    @Test func aLetterIsTypedWhateverItsKeyDoesElsewhere() throws {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        controller.watchClicks = { _ in nil }
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        controller.onKeyboardFocus = nil
        var ledger = AgentLedger(), pressed: [String] = []
        controller.onAction = { pressed.append($1) }
        defer {
            controller.send(.command(.collapse))
            window.panel.contentView = nil
            window.panel.close()
        }
        let key = AgentSessionKey(agent: .claude, id: "s"), call = AgentToolCall(name: "Bash", subject: "npm install", stage: .command(AgentCommand("npm install")))
        for effect in ledger.reduce(.hook(AgentHookEvent(key: key, kind: .asked(.permission(call, warning: nil), allow: .always)), requestID: "ask", isInFront: false), now: Date()) {
            if case .publish(let activity, let alert) = effect { controller.send(.upsert(activity, alert: alert)) }
        }
        controller.send(.command(.expand))
        controller.send(.selectPage(.activity(AgentLedger.activityID)))
        func press(_ letters: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                      characters: letters, charactersIgnoringModifiers: letters, isARepeat: false, keyCode: code))
            #expect(window.panel.keeps(event), "\(letters)")
        }
        try press("é", code: 19)
        try press("ü", code: 33)
        #expect(pressed.isEmpty && controller.model.expansion.page == .activity(AgentLedger.activityID))
        #expect(controller.state.agentDesk.draft(for: key).words == "éü")
        controller.state.agentDesk.stopWriting()
        try press("2", code: 19)
        #expect(pressed.count == 1, "a digit still presses its button")

        // With an input method every key is a part of something, and an accent key is so on any keyboard.
        window.panel.composes = { true }
        try press("k", code: 40)
        #expect(controller.state.agentDesk.takeKeys().count == 1)
        window.panel.composes = { false }
        controller.state.agentDesk.stopWriting()
        try press("", code: 33)
        try press("e", code: 14)
        #expect(controller.state.agentDesk.takeKeys().count == 2 && pressed.count == 1)
        #expect(controller.state.agentDesk.draft(for: key).words == "éü")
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
