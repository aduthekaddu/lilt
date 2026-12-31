import Foundation
import Testing
@testable import LiltCore

@Suite("The sessions of the coding agents")
struct AgentLedgerTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let one = AgentSessionKey(agent: .claude, id: "1"), two = AgentSessionKey(agent: .codex, id: "2")

    private func hook(_ key: AgentSessionKey, _ kind: AgentHookEvent.Kind, folder: String = "/p/lilt", process: Int32? = 100) -> AgentHookEvent {
        AgentHookEvent(key: key, folder: folder, place: AgentPlace(bundleID: "com.apple.Terminal"), process: process, kind: kind)
    }

    @discardableResult
    private func send(_ ledger: inout AgentLedger, _ key: AgentSessionKey, _ kind: AgentHookEvent.Kind, request: String? = nil, inFront: Bool = false,
                      after seconds: TimeInterval = 0) -> [AgentLedgerEffect] {
        ledger.reduce(.hook(hook(key, kind), requestID: request, isInFront: inFront), now: t0 + seconds)
    }

    private func ask(_ command: String) -> AgentHookEvent.Kind {
        .asked(.permission(AgentToolCall(name: "Bash", subject: command, stage: .command(AgentCommand(command))), warning: nil), allow: .always)
    }

    private func alerts(_ effects: [AgentLedgerEffect]) -> Bool { effects.contains { if case .publish(_, alert: true) = $0 { true } else { false } } }
    private func replies(_ effects: [AgentLedgerEffect]) -> [String: AgentAnswer] {
        effects.reduce(into: [:]) { if case .reply(let id, let answer) = $1 { $0[id] = answer } }
    }

    // MARK: - Reported on the pull request

    /// The card swaps when its identity changes. Work that goes on keeps its place.
    @Test func otherWordsAndOtherWorkAreNewAndWorkThatGoesOnIsNot() {
        func tool(_ name: String, _ subject: String) -> AgentStage { .tool(work: .read, name: name, subject: subject) }
        #expect(tool("Read", "A.swift").identity != tool("Read", "B.swift").identity)
        #expect(AgentStage.prompt("one").identity != AgentStage.prompt("two").identity)
        #expect(AgentStage.message("one").identity != AgentStage.message("two").identity)
        #expect(AgentStage.failure("one").identity != AgentStage.failure("two").identity)
        #expect(AgentStage.message("one").identity != AgentStage.failure("one").identity)
        #expect(AgentStage.command(AgentCommand("make")).identity == AgentStage.command(AgentCommand("make", output: ["done"], outcome: .succeeded)).identity)
        let first = AgentDiff(path: "a.swift", old: "a", new: "b"), numbered = AgentDiff(path: "a.swift", old: "a", new: "b", firstLine: 40)
        #expect(AgentStage.diff(first).identity == AgentStage.diff(numbered).identity)
    }

    @Test func aNewTurnShowsNothingOfTheLastOne() {
        var ledger = AgentLedger()
        send(&ledger, one, .toolStarted(AgentToolCall(id: "a", name: "Edit", subject: "Old.swift", stage: .diff(AgentDiff(path: "Old.swift", old: "a", new: "b")))))
        send(&ledger, one, .finished("Changed Old.swift"), after: 5)
        send(&ledger, one, .prompt("Now do something else"), after: 60)
        let session = ledger.sessions[0]
        #expect(session.headline == "Thinking…" && session.stage == .prompt("Now do something else"))
        #expect(session.steps.isEmpty && !session.diff.hasChanges)
        #expect(session.turnLength(at: t0 + 63) == 3)
    }

    @Test func readingAFileLeavesTheLastChangeOnScreen() {
        var ledger = AgentLedger()
        let edit = AgentStage.diff(AgentDiff(path: "New.swift", old: "a", new: "b"))
        send(&ledger, one, .prompt("Go"))
        send(&ledger, one, .toolStarted(AgentToolCall(id: "a", name: "Read", subject: "Old.swift", stage: .tool(work: .read, name: "Read", subject: "Old.swift"))))
        #expect(ledger.sessions[0].stage == .tool(work: .read, name: "Read", subject: "Old.swift"))
        send(&ledger, one, .toolStarted(AgentToolCall(id: "b", name: "Edit", subject: "New.swift", stage: edit)))
        send(&ledger, one, .toolStarted(AgentToolCall(id: "c", name: "Read", subject: "Old.swift", stage: .tool(work: .read, name: "Read", subject: "Old.swift"))))
        #expect(ledger.sessions[0].stage == edit)
    }

    @Test func twoAgentsMayUseTheSameSessionID() {
        var ledger = AgentLedger()
        send(&ledger, AgentSessionKey(agent: .claude, id: "x"), .prompt("a"))
        send(&ledger, AgentSessionKey(agent: .codex, id: "x"), .prompt("b"))
        #expect(ledger.sessions.map(\.stage) == [.prompt("a"), .prompt("b")])
    }

    /// No hook reports the end of a call that never ran.
    @Test func aDeniedCallIsRedInTheScore() {
        var ledger = AgentLedger()
        send(&ledger, one, .toolStarted(AgentToolCall(id: "a", name: "Bash", subject: "rm x", stage: .command(AgentCommand("rm x")))))
        send(&ledger, one, ask("rm x"), request: "r")
        _ = ledger.reduce(.action(AgentAction.deny("r").id), now: t0 + 1)
        #expect(ledger.sessions[0].steps.map(\.outcome) == [.failed])
    }

    @Test func aStartInTheMiddleOfATurnDoesNotEndIt() {
        var ledger = AgentLedger()
        send(&ledger, one, .started)
        #expect(ledger.sessions[0].phase == .ready && ledger.board?.showsWhenClosed == false)
        send(&ledger, one, .prompt("Go"))
        send(&ledger, one, .started)
        #expect(ledger.sessions[0].phase == .thinking && ledger.board?.showsWhenClosed == true)
    }

    @Test func requestsOfOneSessionWaitInLine() {
        var ledger = AgentLedger()
        send(&ledger, one, ask("ls"), request: "r1")
        #expect(replies(send(&ledger, one, ask("rm x"), request: "r2", after: 1)).isEmpty)
        #expect(ledger.board?.front.request?.id == "r1" && ledger.board?.waiting == 2)
        #expect(replies(ledger.reduce(.action(AgentAction.allow("r1").id), now: t0 + 2)) == ["r1": .allow])
        #expect(ledger.board?.front.request?.id == "r2")
        // A second press on the button that is gone answers nothing.
        #expect(replies(ledger.reduce(.action(AgentAction.allow("r1").id), now: t0 + 2)).isEmpty)
        #expect(ledger.board?.front.request?.id == "r2")
    }

    @Test func aNoticeAboutARequestIsNoSecondAlarm() {
        var ledger = AgentLedger()
        #expect(alerts(send(&ledger, one, ask("ls"), request: "r1")))
        #expect(!alerts(send(&ledger, one, .calling("Claude needs your permission"), after: 6)))
        #expect(ledger.board?.front.phase == .waiting)
    }

    /// Claude tells about every prompt once more after six seconds, also about one that only its window can answer.
    @Test func aNoticeAboutACallForTheWindowIsNoSecondAlarm() throws {
        var ledger = AgentLedger()
        func take(_ name: String, _ more: [String: Any], after seconds: TimeInterval) throws -> [AgentLedgerEffect] {
            let payload = more.merging(["hook_event_name": name, "session_id": "s"]) { more, _ in more }
            let event = try #require(AgentHookProtocol.parse(data: try JSONSerialization.data(withJSONObject: ["agent": "claude", "payload": payload])))
            return ledger.reduce(.hook(event, requestID: nil, isInFront: false), now: t0 + seconds)
        }
        // More answers than the island has room for.
        let question: [String: Any] = ["question": "Which?", "options": ["A", "B", "C", "D", "E"].map { ["label": $0] }]
        let notice = ["notification_type": "permission_prompt", "message": "Claude needs your permission"]
        #expect(alerts(try take("PermissionRequest", ["tool_name": "AskUserQuestion", "tool_input": ["questions": [question]]], after: 0)))
        #expect(!alerts(try take("Notification", notice, after: 6)))
        #expect(ledger.sessions[0].headline == "Has a question")
        // No request tells about a command that wants to reach the network from the sandbox. The notice is all there is.
        _ = try take("PreToolUse", ["tool_name": "Bash", "tool_input": ["command": "curl example.org"]], after: 20)
        #expect(alerts(try take("Notification", notice, after: 26)))
    }

    // MARK: - Requests

    @Test func answeringInTheTerminalTakesTheRequestAway() {
        var ledger = AgentLedger()
        send(&ledger, one, ask("ls"), request: "r1")
        _ = ledger.reduce(.requestGone("r1"), now: t0 + 1)
        #expect(ledger.board?.front.request == nil)
        // The agent may also just go on, with the connection still open.
        send(&ledger, one, ask("ls"), request: "r2", after: 2)
        let done = send(&ledger, one, .toolEnded(AgentToolCall(name: "Bash", subject: "ls"), failed: false), after: 3)
        #expect(replies(done) == ["r2": .elsewhere])
    }

    /// Codex asks in its own window only once its hook has ended.
    @Test func answeringInTheAgentsWindowLetsTheAgentAskThere() {
        var ledger = AgentLedger()
        send(&ledger, one, ask("make"), request: "r")
        let effects = ledger.reduce(.action(AgentAction.jump(one).id), now: t0 + 1)
        #expect(replies(effects) == ["r": .elsewhere])
        #expect(effects.contains { if case .jump = $0 { true } else { false } })
        #expect(ledger.sessions[0].phase == .calling)
        #expect(ledger.sessions[0].stage == .command(AgentCommand("make")))
        send(&ledger, one, .toolEnded(AgentToolCall(name: "Bash", subject: "make", stage: .command(AgentCommand("make"))), failed: false), after: 9)
        #expect(ledger.sessions[0].phase == .thinking)
    }

    /// Two helpers of one session may ask for the same command.
    @Test func theEndOfOneCommandLeavesTheSameQuestionOfAnother() {
        var ledger = AgentLedger()
        let ended = AgentHookEvent.Kind.toolEnded(AgentToolCall(name: "Bash", subject: "make", stage: .command(AgentCommand("make"))), failed: false)
        send(&ledger, one, ask("make"), request: "r1")
        send(&ledger, one, ask("make"), request: "r2")
        _ = ledger.reduce(.action(AgentAction.allow("r1").id), now: t0 + 1)
        #expect(replies(send(&ledger, one, ended, after: 2)).isEmpty)
        #expect(ledger.sessions[0].requests.map(\.id) == ["r2"])
        #expect(replies(send(&ledger, one, ended, after: 3)) == ["r2": .elsewhere])
    }

    /// Claude ignores an Allow for it. The way to the window stands where Allow does, so the keys mean what they mean for any other request.
    @Test func whatOnlyTheWindowCanAllowIsDeniedHereOrAnsweredThere() throws {
        let asks = AgentHookEvent.Kind.asked(.permission(AgentToolCall(name: "computer-use request access"), warning: nil), allow: .inItsWindow)
        var ledger = AgentLedger()
        #expect(alerts(send(&ledger, one, asks, request: "r1")))
        let board = try #require(ledger.board)
        #expect(board.actions.map(\.title) == ["Answer in Terminal", "Deny"])
        #expect(board.actions.map(\.id) == [AgentAction.jump(one).id, AgentAction.deny("r1").id])
        // Once is enough.
        #expect(board.answerElsewhere == nil)

        #expect(replies(ledger.reduce(.action(AgentAction.deny("r1").id), now: t0 + 1)) == ["r1": .deny])
        #expect(ledger.board?.front.request == nil)

        send(&ledger, one, asks, request: "r2", after: 2)
        #expect(replies(ledger.reduce(.action(AgentAction.jump(one).id), now: t0 + 3)) == ["r2": .elsewhere])
        #expect(ledger.sessions[0].phase == .calling)
    }

    @Test func aPlanOrQuestionAnsweredInTheTerminalGoesAway() {
        var ledger = AgentLedger()
        send(&ledger, one, .asked(.plan("First this."), allow: .once), request: "p")
        #expect(replies(send(&ledger, one, .toolEnded(AgentToolCall(name: "Read", subject: "a", stage: .idle), failed: false), after: 1)).isEmpty)
        #expect(replies(send(&ledger, one, .toolEnded(AgentToolCall(name: "ExitPlanMode", subject: "", stage: .idle), failed: false), after: 2)) == ["p": .elsewhere])
        let question = AgentQuestion(text: "Which?", header: "", options: [.init("A", detail: ""), .init("B", detail: "")], allowsSeveral: false)
        send(&ledger, one, .asked(.questions([question], picks: [[]], position: 0), allow: .once), request: "q", after: 3)
        #expect(replies(send(&ledger, one, .toolEnded(AgentToolCall(name: "AskUserQuestion", subject: "", stage: .idle), failed: false), after: 4)) == ["q": .elsewhere])
    }

    @Test func aProcessIsWatchedAgainAfterEverythingWasLetGo() {
        var ledger = AgentLedger()
        #expect(send(&ledger, one, .prompt("Go")).contains(.watch(100)))
        _ = ledger.reduce(.releaseAll, now: t0 + 1)
        #expect(send(&ledger, one, .prompt("Go"), after: 2).contains(.watch(100)))
    }

    @Test func questionsAreAnsweredOneAfterTheOther() {
        var ledger = AgentLedger()
        let questions = [AgentQuestion(text: "Which?", options: [.init("A"), .init("B")]),
                         AgentQuestion(text: "What?", options: [.init("C"), .init("D"), .init("E")], allowsSeveral: true)]
        send(&ledger, one, .asked(.questions(questions, picks: [[], []], position: 0), allow: .once), request: "q")
        #expect(ledger.board?.actions.map(\.title) == ["A", "B"])
        #expect(replies(ledger.reduce(.action(AgentAction.pick("q#0", 1).id), now: t0)).isEmpty)
        #expect(ledger.board?.front.request?.question?.text == "What?")
        // A late press on the first question is no answer to the second.
        _ = ledger.reduce(.action(AgentAction.pick("q#0", 0).id), now: t0)
        #expect(ledger.board?.front.request?.picked == [])
        // Nothing is picked yet, so there is nothing to send.
        #expect(replies(ledger.reduce(.action(AgentAction.send("q#1").id), now: t0)).isEmpty)
        for option in [2, 0, 1, 1] { _ = ledger.reduce(.action(AgentAction.pick("q#1", option).id), now: t0) }
        #expect(replies(ledger.reduce(.action(AgentAction.send("q#1").id), now: t0)) == ["q": .answers([["B"], ["C", "E"]])])
        #expect(ledger.board?.front.request == nil)
    }

    @Test func whatIsHardToTakeBackIsNeverAllowedForGood() {
        var ledger = AgentLedger()
        let call = AgentToolCall(name: "Bash", subject: "rm -rf /tmp/x")
        send(&ledger, one, .asked(.permission(call, warning: "Deletes files for good"), allow: .always), request: "r")
        #expect(ledger.board?.actions.map(\.title) == ["Allow", "Deny"])
    }

    @Test func quittingLeavesEveryRequestToTheAgent() {
        var ledger = AgentLedger()
        send(&ledger, one, ask("a"), request: "r1")
        send(&ledger, two, ask("b"), request: "r2")
        let effects = ledger.reduce(.releaseAll, now: t0)
        #expect(replies(effects) == ["r1": .elsewhere, "r2": .elsewhere])
        #expect(effects.contains(.end) && ledger.board == nil)
    }

    // MARK: - The score

    @Test func everyToolCallIsOneBar() {
        var ledger = AgentLedger()
        let edit = AgentToolCall(id: "1", name: "Edit", subject: "a.swift", stage: .diff(AgentDiff(path: "a.swift", old: "a", new: "b\nc")))
        let run = AgentToolCall(id: "2", name: "Bash", subject: "make", stage: .command(AgentCommand("make")))
        send(&ledger, one, .toolStarted(edit))
        send(&ledger, one, .toolStarted(edit))
        send(&ledger, one, .toolStarted(run))
        #expect(ledger.sessions[0].steps.map(\.outcome) == [.running, .running])
        send(&ledger, one, .toolEnded(run, failed: true))
        send(&ledger, one, .toolEnded(edit, failed: false))
        #expect(ledger.sessions[0].steps.map(\.outcome) == [.done, .failed])
        #expect(ledger.sessions[0].diff == AgentDiffStats(added: 2, removed: 1, files: [AgentChangedFile("a.swift", added: 2, removed: 1)]))
    }

    @Test func aFileThatChangesTwiceIsListedOnceInItsPlace() {
        var stats = AgentDiffStats()
        for (path, new) in [("/p/a.swift", "1"), ("/p/Sources/b.swift", "2\n3"), ("/p/a.swift", "4\n5\n6")] { stats.record(AgentDiff(path: path, old: "", new: new)) }
        #expect(stats.files == [AgentChangedFile("/p/a.swift", added: 4), AgentChangedFile("/p/Sources/b.swift", added: 2)])
        #expect(stats.files.map { $0.place(in: "/p") } == ["", "Sources"])
        #expect(AgentChangedFile.location(of: "Sources/b.swift", in: "/p") == "/p/Sources/b.swift")
        #expect(AgentChangedFile.location(of: "Sources/b.swift", in: nil) == nil)
    }

    @Test func helpersPlayInTheScoreButKeepQuietOtherwise() {
        var ledger = AgentLedger()
        send(&ledger, one, .toolStarted(AgentToolCall(id: "1", name: "Task", subject: "Look for callers")))
        var read = hook(one, .toolStarted(AgentToolCall(id: "2", name: "Read", subject: "a.swift")))
        read.isHelper = true
        _ = ledger.reduce(.hook(read, requestID: nil, isInFront: false), now: t0)
        #expect(ledger.sessions[0].headline == "Delegating Look for callers")
        #expect(ledger.sessions[0].steps.count == 2)
    }

    @Test func theScoreHasAnEnd() {
        var ledger = AgentLedger()
        for index in 0..<200 { send(&ledger, one, .toolStarted(AgentToolCall(id: "\(index)", name: "Read"))) }
        #expect(ledger.sessions[0].steps.count == AgentSession.maximumSteps)
        #expect(ledger.sessions[0].steps.last?.id == 199)
    }

    // MARK: - Which one is in front

    @Test func theFrontStaysWhileItWorks() {
        var ledger = AgentLedger()
        send(&ledger, one, .prompt(nil))
        send(&ledger, two, .prompt(nil), after: 1)
        send(&ledger, two, .toolStarted(AgentToolCall(name: "Read")), after: 2)
        #expect(ledger.board?.focus == one)
        send(&ledger, two, ask("ls"), request: "r", after: 3)
        #expect(ledger.board?.focus == two)
        // Another request must not slide under a press that is on its way.
        send(&ledger, one, ask("rm x"), request: "s", after: 4)
        #expect(ledger.board?.focus == two)
        _ = ledger.reduce(.action(AgentAction.deny("r").id), now: t0 + 5)
        #expect(ledger.board?.focus == one)
    }

    @Test func aPickedSessionStaysInFront() {
        var ledger = AgentLedger()
        send(&ledger, one, .finished(nil))
        send(&ledger, two, .prompt(nil), after: 1)
        #expect(ledger.board?.focus == two)
        _ = ledger.reduce(.action(AgentAction.focus(one).id), now: t0 + 2)
        send(&ledger, two, .toolStarted(AgentToolCall(name: "Read")), after: 3)
        #expect(ledger.board?.focus == one)
    }

    // MARK: - News and rest

    @Test func aTurnYouWatchedEndQuietly() {
        var ledger = AgentLedger()
        send(&ledger, one, .prompt(nil))
        #expect(!alerts(send(&ledger, one, .finished("Done"), inFront: true, after: 3)))
        send(&ledger, one, .prompt(nil), after: 10)
        let told = send(&ledger, one, .finished("Done"), after: 82)
        #expect(alerts(told) && told.contains(.sound(.agentDone)))
        #expect(ledger.sessions[0].headline == "Done in 1m 12s")
    }

    @Test func theClosedIslandForgetsAFinishedTurn() {
        var ledger = AgentLedger()
        send(&ledger, one, .prompt(nil))
        send(&ledger, one, .finished(nil), after: 5)
        #expect(ledger.board?.showsWhenClosed == true)
        _ = ledger.reduce(.sweep, now: t0 + 5 + AgentLedger.newsLifetime)
        #expect(ledger.board?.showsWhenClosed == false)
        #expect(ledger.reduce(.sweep, now: t0 + 5 + AgentLedger.finishedLifetime).contains(.end))
    }

    @Test func aStoppedTurnIsNoNews() {
        var ledger = AgentLedger()
        send(&ledger, one, .prompt(nil))
        send(&ledger, one, ask("ls"), request: "r")
        let stopped = send(&ledger, one, .interrupted, after: 1)
        #expect(!alerts(stopped) && replies(stopped) == ["r": .elsewhere])
        #expect(ledger.board?.showsWhenClosed == false && ledger.board?.busy == 0)
    }

    @Test func aSessionEndsWithItsProcess() {
        var ledger = AgentLedger()
        #expect(send(&ledger, one, .prompt(nil)).contains(.watch(100)))
        #expect(!send(&ledger, one, .toolStarted(AgentToolCall(name: "Read"))).contains(.watch(100)))
        #expect(ledger.reduce(.processEnded(100), now: t0 + 1).contains(.end))
    }

    /// Without a timer nothing wakes the Mac. A busy agent's process is watched instead.
    @Test func aWatchedBusySessionNeedsNoTimer() {
        var ledger = AgentLedger()
        #expect(send(&ledger, one, .prompt(nil)).contains(.sweep(after: nil)))
        let blind = ledger.reduce(.hook(hook(two, .prompt(nil), process: nil), requestID: nil, isInFront: false), now: t0)
        #expect(blind.contains(.sweep(after: AgentLedger.silence)))
    }

    @Test func aStatusLineAloneIsNoSession() {
        var ledger = AgentLedger()
        send(&ledger, one, .vitals(context: 0.5, limits: nil))
        #expect(ledger.board == nil)
    }

    @Test func thereIsRoomForTheNewestSession() {
        var ledger = AgentLedger()
        for index in 0...AgentLedger.maximumSessions { send(&ledger, AgentSessionKey(agent: .claude, id: "\(index)"), .finished(nil), after: Double(index)) }
        #expect(ledger.sessions.count == AgentLedger.maximumSessions)
        #expect(!ledger.sessions.contains { $0.key.id == "0" })
    }

    // MARK: - Words

    @Test(arguments: [("/Users/a/code/lilt", "lilt"), ("/Users/a/code/.worktrees/lilt/agent-island", "lilt"), ("/", nil)] as [(String, String?)])
    func aWorktreeIsNamedAfterItsProject(folder: String, name: String?) { #expect(AgentLedger.project(folder) == name) }

    @Test(arguments: [(3.2, "3s"), (60, "1m"), (252, "4m 12s"), (3900, "1h 5m")])
    func lengthsAreShort(seconds: Double, words: String) { #expect(AgentLedger.length(seconds) == words) }

    @Test func limitsOnlyFillUpUntilTheyReset() {
        func limits(_ used: Double, resets: TimeInterval) -> AgentLimits { AgentLimits(agent: .claude, windows: [.init(name: "5h", used: used, resetsAt: t0 + resets)], readAt: t0) }
        var ledger = AgentLedger()
        send(&ledger, one, .prompt(nil))
        _ = ledger.reduce(.limits(limits(0.6, resets: 100)), now: t0)
        _ = ledger.reduce(.limits(limits(0.4, resets: 100)), now: t0)
        #expect(ledger.limits[0].windows[0].used == 0.6)
        _ = ledger.reduce(.limits(limits(0.1, resets: 18_100)), now: t0)
        #expect(ledger.limits[0].windows[0].used == 0.1)
        #expect(ledger.limits[0].tightest(at: t0 + 20_000)?.used(at: t0 + 20_000) == 0)
    }

    @Test func aCodexSessionFileEndsWithItsLimits() {
        let line = #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":100000},"model_context_window":400000},"rate_limits":{"primary":{"used_percent":30,"resets_at":800003600},"secondary":{"used_percent":12.5,"resets_at":800600000}}}}"#
        let tail = Data(("half a line\n" + line + "\n{\"type\":\"other\"}\n").utf8)
        let read = AgentLimits.codexTail(tail, now: Date(timeIntervalSince1970: 800_000_000))
        #expect(read.context == 0.25)
        #expect(read.limits?.windows.map(\.used) == [0.3, 0.125])
    }
}
