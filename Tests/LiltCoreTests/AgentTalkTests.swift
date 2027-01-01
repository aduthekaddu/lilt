import Foundation
import Testing
@testable import LiltCore

/// Words the user types for an agent: they get to it once, at the first moment it can hear them, and never answer something
/// they were not typed for.
@Suite("Talking to an agent")
struct AgentTalkTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let claude = AgentSessionKey(agent: .claude, id: "1"), codex = AgentSessionKey(agent: .codex, id: "2")
    private let read = AgentToolCall(id: "a", name: "Read", subject: "a.swift")

    /// The ledger, and what it told the agents.
    private struct Talk {
        var ledger = AgentLedger()
        var held: Set<AgentSessionKey> = []
        var replies: [String: AgentAnswer] = [:]
        var alerts = 0
        var session: AgentSession { ledger.sessions[0] }

        mutating func send(_ event: AgentLedgerEvent, at now: Date) {
            for effect in ledger.reduce(event, now: now) {
                switch effect {
                case .reply(let id, let answer): replies[id] = answer
                case .hold(let sessions): held = sessions
                case .publish(_, alert: true): alerts += 1
                default: break
                }
            }
        }
    }

    /// Sends a hook the way the server does: one that can carry words waits when there are some.
    private func hook(_ talk: inout Talk, _ key: AgentSessionKey, _ kind: AgentHookEvent.Kind, _ id: String = "", carries: Bool = true, isHelper: Bool = false, after seconds: TimeInterval = 0) {
        var event = AgentHookEvent(key: key, folder: "/p/lilt", process: 100, isHelper: isHelper, kind: kind)
        switch kind {
        case .toolEnded, .finished: event.canCarryWords = carries && !isHelper
        default: break
        }
        let waits = event.isBlocking || event.canCarryWords && talk.held.contains(key)
        talk.send(.hook(event, requestID: waits ? id : nil, isInFront: false), at: t0 + seconds)
    }

    private func working(_ key: AgentSessionKey) -> Talk {
        var talk = Talk()
        hook(&talk, key, .prompt("Go"))
        hook(&talk, key, .toolStarted(read))
        return talk
    }

    // MARK: - While it works

    @Test func wordsGoWithTheEndOfTheNextStep() {
        for key in [claude, codex] {
            var talk = working(key)
            #expect(talk.session.reach == .nextStep)
            talk.send(.say(key, AgentRemark("  Use the async version \n"), answering: nil), at: t0)
            #expect(talk.held == [key] && talk.session.remarks == [AgentRemark("Use the async version")])
            hook(&talk, key, .toolEnded(read, failed: false), "end")
            #expect(talk.replies == ["end": .say("Use the async version")])
            #expect(talk.held.isEmpty && talk.session.remarks.isEmpty)
            #expect(talk.session.headline == "Read your note" && talk.session.phase == .thinking)
        }
    }

    /// The card shows a few plain lines of what the agent said. Copy Answer gives all of it.
    @Test func theAnswerIsKeptAsTheAgentWroteIt() throws {
        func stop(_ words: String, _ more: [String: Any] = [:]) throws -> AgentHookEvent {
            let payload = ["hook_event_name": "Stop", "session_id": "s", "last_assistant_message": words].merging(more) { $1 }
            return try #require(AgentHookProtocol.parse(data: JSONSerialization.data(withJSONObject: ["agent": "claude", "payload": payload] as [String: Any])))
        }
        let code = "```swift\nlet a = 1\n```", long = String(repeating: "word ", count: 400)
        for words in [code, long] {
            var talk = Talk()
            talk.send(.hook(try stop(words), requestID: nil, isInFront: false), at: t0)
            #expect(talk.ledger.sessions.first?.answer == words)
            talk.send(.hook(AgentHookEvent(key: try stop(words).key, kind: .prompt("Next")), requestID: nil, isInFront: false), at: t0)
            #expect(talk.ledger.sessions.first?.answer == nil)
        }
        // It went on with a note instead of stopping, and then the card shows other words.
        var talk = working(AgentSessionKey(agent: .claude, id: "s"))
        talk.send(.say(talk.session.key, AgentRemark("And the tests"), answering: nil), at: t0)
        talk.send(.hook(try stop("Done"), requestID: "end", isInFront: false), at: t0)
        hook(&talk, talk.session.key, .calling("Sign in"))
        #expect(talk.session.stage == .message("Sign in") && talk.session.answer == nil)
        #expect(try stop(String(repeating: "a", count: 60_000)).answer == nil)
        #expect(try stop(code, ["shortened": true]).answer == nil)
    }

    @Test func aNoteStaysWithItsProcessInASharedFolder() throws {
        func step(_ process: Int32?) throws -> AgentHookEvent {
            let data = Data(#"{"hook_event_name":"PostToolUse","tool_name":"Read"}"#.utf8)
            let message = try #require(AgentHookProtocol.message(agent: .claude, payload: data, folder: "/p", place: [:], process: process))
            return try #require(AgentHookProtocol.parse(data: message))
        }
        var talk = Talk()
        let first = try step(101), second = try step(102)
        talk.send(.hook(first, requestID: nil, isInFront: false), at: t0)
        talk.send(.say(first.key, AgentRemark("Only for you"), answering: nil), at: t0)
        talk.send(.hook(second, requestID: "other", isInFront: false), at: t0)
        #expect(talk.replies["other"] == AgentAnswer.elsewhere)
        talk.send(.hook(try step(101), requestID: "mine", isInFront: false), at: t0)
        #expect(talk.replies["mine"] == .say("Only for you"))

        let unknown = try step(nil)
        talk.send(.hook(unknown, requestID: nil, isInFront: false), at: t0)
        let session = try #require(talk.ledger.sessions.first { $0.key == unknown.key })
        #expect(session.reach == nil && !unknown.canCarryWords)
        talk.send(.say(unknown.key, AgentRemark("No recipient"), answering: nil), at: t0)
        #expect(talk.held.isEmpty)
    }

    @Test func severalNotesGoTogetherWithTheLinesTheyAreAbout() {
        var talk = working(claude)
        talk.send(.say(claude, AgentRemark("Make this a constant", line: .init(file: "Sources/a.swift", number: 42, text: "    let limit = 30")), answering: nil), at: t0)
        talk.send(.say(claude, AgentRemark("And add a test"), answering: nil), at: t0)
        hook(&talk, claude, .toolEnded(read, failed: true), "end")
        #expect(talk.replies == ["end": .say("About Sources/a.swift, line 42:\n> let limit = 30\nMake this a constant\n\nAnd add a test")])
    }

    /// A helper of the agent has a talk of its own, which the user does not see.
    @Test func aHelpersStepCarriesNothing() {
        var talk = working(claude)
        talk.send(.say(claude, AgentRemark("Stop reading"), answering: nil), at: t0)
        hook(&talk, claude, .toolEnded(read, failed: false), "helper", isHelper: true)
        #expect(talk.replies.isEmpty && talk.session.remarks.count == 1)
    }

    @Test func aNoteCanBeTakenBackUntilItIsHeard() {
        var talk = working(claude)
        talk.send(.say(claude, AgentRemark("Never mind"), answering: nil), at: t0)
        talk.send(.unsay(claude), at: t0)
        #expect(talk.held.isEmpty)
        // This hook was let in just before that.
        var event = AgentHookEvent(key: claude, kind: .toolEnded(read, failed: false))
        event.canCarryWords = true
        talk.send(.hook(event, requestID: "end", isInFront: false), at: t0)
        #expect(talk.replies == ["end": .elsewhere])
        #expect(talk.session.headline == "Thinking…")
    }

    @Test func aTurnThatWouldEndGoesOnWithTheNote() {
        var talk = working(claude)
        talk.send(.say(claude, AgentRemark("Also fix the docs"), answering: nil), at: t0)
        hook(&talk, claude, .finished("All done"), "stop")
        #expect(talk.replies == ["stop": .say("Also fix the docs")])
        #expect(talk.session.phase == .thinking && talk.alerts == 0)
        // The other hook of the same moment listens for a turn that did not end.
        hook(&talk, claude, .listens, "ear")
        #expect(talk.session.reach == .nextStep)
        hook(&talk, claude, .toolStarted(read))
        #expect(talk.replies["ear"] == .elsewhere)
        hook(&talk, claude, .finished("Now all done"), "", after: 9)
        #expect(talk.session.phase == .finished && talk.alerts == 1)
    }

    /// Lilt was busy for longer than a hook waits, so nobody read the answer.
    @Test(arguments: [false, true])
    func failedNotesReturnInOrderWhicheverHookClosesFirst(reverse: Bool) {
        var talk = working(claude)
        let notes = ["a", "b", "c"].map { AgentRemark(String(repeating: $0, count: 5000)) }
        for note in notes { talk.send(.say(claude, note, answering: nil), at: t0) }
        hook(&talk, claude, .toolEnded(read, failed: false), "one")
        hook(&talk, claude, .toolEnded(read, failed: false), "two")
        #expect(talk.replies["one"] == .say(notes[0].words) && talk.replies["two"] == .say(notes[1].words))
        for id in reverse ? ["two", "one"] : ["one", "two"] { talk.send(.requestGone(id), at: t0) }
        #expect(talk.session.remarks == notes)
        hook(&talk, claude, .toolEnded(read, failed: false), "retry")
        #expect(talk.replies["retry"] == .say(notes[0].words))
    }

    @Test func aSuccessfulDeliveryLeavesOnlyTheOtherNoteToRetry() {
        var talk = working(claude)
        let first = AgentRemark(String(repeating: "a", count: 5000))
        talk.send(.say(claude, first, answering: nil), at: t0)
        talk.send(.say(claude, AgentRemark(String(repeating: "b", count: 5000)), answering: nil), at: t0)
        hook(&talk, claude, .toolEnded(read, failed: false), "one")
        hook(&talk, claude, .toolEnded(read, failed: false), "two")
        talk.send(.delivered("two"), at: t0)
        talk.send(.requestGone("one"), at: t0)
        talk.send(.requestGone("two"), at: t0)
        #expect(talk.session.remarks == [first] && talk.held == [claude])
    }

    @Test func aNoteNobodyTookWaitsForTheNextStep() {
        var talk = working(claude)
        talk.send(.say(claude, AgentRemark("First"), answering: nil), at: t0)
        hook(&talk, claude, .toolEnded(read, failed: false), "late")
        talk.send(.say(claude, AgentRemark("Second"), answering: nil), at: t0)
        talk.send(.requestGone("late"), at: t0)
        #expect(talk.session.remarks.map(\.words) == ["First", "Second"] && talk.held == [claude])
        hook(&talk, claude, .toolEnded(read, failed: false), "next")
        #expect(talk.replies["next"] == .say("First\n\nSecond"))
        talk.send(.requestGone("late"), at: t0)
        #expect(talk.session.remarks.isEmpty)
    }

    /// The turn was to go on with the note. Nobody took the note, so the turn is over, and the hook that listens can still start the next.
    @Test(arguments: [false, true]) func aNoteNobodyTookAtTheEndLeavesTheTurnEnded(listens: Bool) {
        var talk = working(claude)
        if listens { hook(&talk, claude, .listens, "ear") }
        talk.send(.say(claude, AgentRemark("Also fix the docs"), answering: nil), at: t0)
        hook(&talk, claude, .finished("All done"), "stop")
        #expect(talk.session.phase == .thinking && talk.replies["ear"] == nil)
        talk.send(.requestGone("stop"), at: t0 + 3)
        if listens {
            #expect(talk.replies["ear"] == .say("Also fix the docs") && talk.session.phase == .thinking && talk.session.remarks.isEmpty && talk.alerts == 0)
            // Nor did this one. Now the turn is over for sure, and the words wait for the next hook that listens.
            talk.send(.requestGone("ear"), at: t0 + 4)
            #expect(talk.session.phase == .finished && talk.session.stage == .message("All done") && talk.session.reach == nil)
            #expect(talk.session.remarks == [AgentRemark("Also fix the docs")])
        } else {
            #expect(talk.session.phase == .finished && talk.session.stage == .message("All done") && talk.alerts == 1)
            #expect(talk.session.remarks == [AgentRemark("Also fix the docs")])
            hook(&talk, claude, .listens, "ear")
            #expect(talk.replies["ear"] == .say("Also fix the docs"))
        }
    }

    // MARK: - After its turn

    @Test func wordsWakeAnAgentWhoseTurnIsOver() {
        // The two hooks of the same moment come in either order.
        for isEarFirst in [true, false] {
            var talk = working(claude)
            if isEarFirst { hook(&talk, claude, .listens, "ear") }
            hook(&talk, claude, .finished("Done"), after: 5)
            if !isEarFirst { hook(&talk, claude, .listens, "ear", after: 5) }
            #expect(talk.session.reach == .wake && talk.session.phase == .finished && talk.replies.isEmpty)
            talk.send(.say(claude, AgentRemark("Now write the release notes"), answering: nil), at: t0 + 60)
            #expect(talk.replies == ["ear": .say("Now write the release notes")])
            #expect(talk.session.phase == .thinking && talk.session.stage == .prompt("Now write the release notes") && talk.session.steps.isEmpty)
            #expect(talk.session.turnLength(at: t0 + 63) == 3 && talk.session.reach == .nextStep)
        }
    }

    /// The hook that listens ended in the very moment the user pressed Return. Claude sleeps on, and the page says so.
    @Test func aWakeUpNobodyHeardLeavesTheTurnEnded() {
        var talk = working(claude)
        hook(&talk, claude, .finished("All done"))
        hook(&talk, claude, .listens, "ear")
        let ended = talk.session
        talk.send(.say(claude, AgentRemark("Now the docs"), answering: nil), at: t0 + 60)
        #expect(talk.session.phase == .thinking && talk.session.stage == .prompt("Now the docs"))
        talk.send(.requestGone("ear"), at: t0 + 61)
        #expect(talk.session.phase == .finished && talk.session.stage == .message("All done") && talk.session.steps == ended.steps && talk.session.turnEndedAt == ended.turnEndedAt)
        #expect(talk.session.remarks == [AgentRemark("Now the docs")] && talk.session.reach == nil)
        // The next time it is there it hears them.
        hook(&talk, claude, .listens, "next")
        #expect(talk.replies["next"] == .say("Now the docs") && talk.session.phase == .thinking)
        // Once the agent works, a connection that goes changes nothing.
        hook(&talk, claude, .toolStarted(read))
        talk.send(.requestGone("next"), at: t0 + 62)
        #expect(talk.session.phase != .finished)
    }

    /// The user typed in the terminal in the moment the words from the notch got lost. That turn goes on, and hears them with its next step.
    @Test(arguments: [true, false]) func aNewPromptStaysWhenTheWordsBeforeItGotLost(wakes: Bool) {
        var talk = working(claude)
        if wakes {
            hook(&talk, claude, .finished("All done"))
            hook(&talk, claude, .listens, "lost")
        }
        talk.send(.say(claude, AgentRemark("Now the docs"), answering: nil), at: t0)
        if !wakes { hook(&talk, claude, .finished("All done"), "lost") }
        #expect(talk.replies["lost"] == .say("Now the docs"))
        hook(&talk, claude, .prompt("In the terminal"))
        talk.alerts = 0
        talk.send(.requestGone("lost"), at: t0 + 1)
        #expect(talk.session.phase == .thinking && talk.session.stage == .prompt("In the terminal") && talk.alerts == 0)
        hook(&talk, claude, .toolEnded(read, failed: false), "next")
        #expect(talk.replies["next"] == .say("Now the docs"))
    }

    @Test func theListeningHookIsLetGoWhenItIsNotNeeded() {
        let ends: [(String, (inout Talk) -> Void)] = [
            ("a new prompt", { self.hook(&$0, self.claude, .prompt("In the terminal")) }),
            ("work", { self.hook(&$0, self.claude, .toolStarted(self.read)) }),
            ("the end of the session", { self.hook(&$0, self.claude, .ended) }),
            ("its process", { $0.send(.processEnded(100), at: self.t0) }),
            ("put away", { $0.send(.action(AgentAction.dismiss(self.claude).id), at: self.t0) }),
            ("half an hour", { $0.send(.sweep, at: self.t0 + AgentLedger.finishedLifetime + 9) }),
            ("the next end of a turn", { self.hook(&$0, self.claude, .listens, "new") }),
            ("the end of Lilt", { $0.send(.releaseAll, at: self.t0) }),
        ]
        for (name, end) in ends {
            var talk = working(claude)
            hook(&talk, claude, .finished("Done"), after: 5)
            hook(&talk, claude, .listens, "ear", after: 5)
            end(&talk)
            #expect(talk.replies == ["ear": .elsewhere], "\(name)")
        }
    }

    @Test func codexIsReachedOnlyWhileItWorks() {
        var talk = working(codex)
        hook(&talk, codex, .finished("Done"), after: 5)
        #expect(talk.session.reach == nil)
        // The turn ended while the user was typing. The words wait for the next one.
        talk.send(.say(codex, AgentRemark("One more thing"), answering: nil), at: t0 + 6)
        hook(&talk, codex, .prompt("Go on"), after: 60)
        hook(&talk, codex, .toolEnded(read, failed: false), "end", after: 61)
        #expect(talk.replies == ["end": .say("One more thing")])
    }

    /// The same, where the hook that listens comes a moment after Return.
    @Test func wordsTypedAsTheTurnEndsWakeClaude() {
        var talk = working(claude)
        hook(&talk, claude, .finished("Done"), carries: false)
        talk.send(.say(claude, AgentRemark("Wait"), answering: nil), at: t0)
        hook(&talk, claude, .listens, "ear")
        #expect(talk.replies == ["ear": .say("Wait")] && talk.session.remarks.isEmpty)
    }

    @Test func otherAgentsAreNotOfferedWords() {
        for agent in [AgentKind.gemini, .cursor, .copilot, .opencode, .antigravity, .custom("mine")] {
            let key = AgentSessionKey(agent: agent, id: "x")
            var talk = working(key)
            #expect(talk.session.reach == nil)
            talk.send(.say(key, AgentRemark("Hello"), answering: nil), at: t0)
            #expect(talk.session.remarks.isEmpty && talk.held.isEmpty)
        }
    }

    // MARK: - Instead of Allow

    private func permission(_ command: String) -> AgentHookEvent.Kind {
        .asked(.permission(AgentToolCall(name: "Bash", subject: command, stage: .command(AgentCommand(command))), warning: nil), allow: .always)
    }

    @Test func wordsTypedForARequestSayNoToItAndToNothingElse() {
        var talk = working(claude)
        hook(&talk, claude, permission("npm install"), "one")
        #expect(talk.session.reach == .answer("one"))
        talk.send(.say(claude, AgentRemark("Use pnpm"), answering: "one"), at: t0)
        #expect(talk.replies == ["one": .say("Use pnpm")] && talk.session.requests.isEmpty)
        #expect(talk.session.steps.last?.outcome == .done || talk.session.steps.last?.outcome == .failed)

        // The agent was answered in its window in that very moment, so nobody read the words.
        talk.send(.requestGone("one"), at: t0)
        #expect(talk.session.remarks == [AgentRemark("Use pnpm")])
        talk.send(.unsay(claude), at: t0)

        // The request went away while the user typed, and another one is there now.
        hook(&talk, claude, permission("git push"), "three")
        talk.send(.say(claude, AgentRemark("Not that one"), answering: "two"), at: t0)
        #expect(talk.replies["three"] == nil && talk.session.requests.map(\.id) == ["three"])
        #expect(talk.session.remarks == [AgentRemark("Not that one")])
    }

    @Test func aNoteForLaterDoesNotAnswerARequestThatCameWhileItWasTyped() {
        var talk = working(claude)
        hook(&talk, claude, permission("git push"), "one")
        talk.send(.say(claude, AgentRemark("Yes, good idea"), answering: nil), at: t0)
        #expect(talk.replies.isEmpty && talk.session.request?.id == "one" && talk.session.remarks.count == 1)
    }

    @Test func aQuestionTakesTheUsersOwnAnswer() {
        let questions = [AgentQuestion(text: "Which?", options: [.init("A"), .init("B")]), AgentQuestion(text: "And?", options: [.init("C")], allowsSeveral: true)]
        var talk = working(claude)
        hook(&talk, claude, .asked(.questions(questions, picks: [[], []], position: 0), allow: .once), "ask")
        talk.send(.say(claude, AgentRemark("Neither"), answering: "ask#0"), at: t0)
        #expect(talk.session.request?.question?.text == "And?" && talk.session.request?.asks == "ask#1")
        talk.send(.action(AgentAction.pick("ask#1", 0).id), at: t0)
        talk.send(.say(claude, AgentRemark("D"), answering: "ask#1"), at: t0)
        #expect(talk.replies == ["ask": .answers([["Neither"], ["C", "D"]])])
    }

    /// Letters typed on the page go to the agent in view. Never one it cannot hear, and never one meant for the app in front.
    @Test func whoHearsWhatIsTypedOnTheOpenPage() {
        func agent(_ key: AgentSessionKey, _ state: AgentPhase) -> AgentSession {
            var session = AgentSession(key: key, project: "lilt", startedAt: t0)
            session.state = state
            return session
        }
        func model(_ session: AgentSession, voiceOver: Bool = false, opens: IslandEvent = .shortcut) -> IslandModel {
            var model = IslandModel(behavior: IslandBehavior(voiceOver: voiceOver))
            _ = model.reduce(.upsert(Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .active, content: .agents(AgentBoard(sessions: [session], focus: session.key)), startedAt: t0), alert: false), now: t0)
            for event in [opens, .selectPage(.activity(AgentLedger.activityID))] { _ = model.reduce(event, now: t0) }
            return model
        }
        #expect(model(agent(claude, .thinking)).agentToTypeTo?.key == claude)
        #expect(model(agent(codex, .finished)).agentToTypeTo == nil, "its turn is over, and nothing wakes it")
        #expect(model(agent(AgentSessionKey(agent: .gemini, id: "3"), .thinking)).agentToTypeTo == nil)
        #expect(model(agent(claude, .thinking), voiceOver: true, opens: .command(.expand)).agentToTypeTo == nil, "the keys may be for the app in front")
        #expect(model(agent(claude, .thinking), voiceOver: true).agentToTypeTo?.key == claude)
        var other = model(agent(claude, .thinking))
        _ = other.reduce(.editing(true), now: t0)
        #expect(other.agentToTypeTo == nil, "something else is being typed")
        other = model(agent(claude, .thinking))
        _ = other.reduce(.selectPage(.home), now: t0)
        #expect(other.agentToTypeTo == nil)
    }

    /// Two agents work. The user writes to the first, and the second one asks, or the first one's turn ends.
    @Test func theAgentBeingWrittenToStaysInView() {
        var ledger = AgentLedger(), model = IslandModel(behavior: IslandBehavior())
        let third = AgentSessionKey(agent: .claude, id: "3")
        func send(_ key: AgentSessionKey, _ kind: AgentHookEvent.Kind, _ id: String? = nil, after seconds: TimeInterval) {
            for effect in ledger.reduce(.hook(AgentHookEvent(key: key, process: 100, kind: kind), requestID: id, isInFront: false), now: t0 + seconds) {
                if case .publish(let activity, let alert) = effect { _ = model.reduce(.upsert(activity, alert: alert), now: t0 + seconds) }
            }
        }
        func inView() -> AgentSessionKey? {
            guard case .activity(let id)? = model.expansion.page, case .agents(let board)? = model.shown(id)?.content else { return nil }
            return board.front.key
        }
        for key in [third, codex, claude] { send(key, .prompt("Go"), after: 0) }
        for event in [IslandEvent.shortcut, .selectPage(.activity(AgentLedger.activityID))] { _ = model.reduce(event, now: t0 + 1) }
        let written = inView()
        #expect(written != nil)
        let other = written == codex ? claude : codex
        _ = model.reduce(.editing(true), now: t0 + 2)
        send(other, permission("rm -rf build"), "one", after: 3)
        #expect(ledger.sessions.contains { $0.request?.id == "one" } && inView() == written)
        if let written { send(written, .finished("Done"), after: 4) }
        #expect(inView() == written, "the end of its turn changes nothing either")
        #expect(model.pageActions.isEmpty, "no key can answer a request that is not in view")
        // Once the words are sent, whoever asked comes.
        _ = model.reduce(.editing(false), now: t0 + 5)
        #expect(inView() == other)
    }

    /// An hour of silence is no reason to lose what the user wrote. The end of the agent is.
    @Test func wordsThatWaitKeepTheirAgent() {
        var talk = working(codex)
        hook(&talk, codex, .finished("Done"), after: 5)
        talk.send(.say(codex, AgentRemark("One more thing"), answering: nil), at: t0 + 6)
        talk.send(.sweep, at: t0 + 9000)
        #expect(talk.ledger.sessions.count == 1)
        hook(&talk, codex, .prompt("Go on"), after: 9001)
        hook(&talk, codex, .toolEnded(read, failed: false), "end", after: 9002)
        #expect(talk.replies == ["end": .say("One more thing")])

        talk.send(.say(codex, AgentRemark("Again"), answering: nil), at: t0 + 9003)
        // More agents than the island keeps. The ones without words go first.
        for index in 0..<40 { hook(&talk, AgentSessionKey(agent: .codex, id: "more \(index)"), .prompt("Go"), after: 9004 + Double(index)) }
        #expect(talk.ledger.sessions.contains { $0.key == codex && $0.remarks.count == 1 })
        talk.send(.processEnded(100), at: t0 + 9100)
        #expect(talk.ledger.sessions.isEmpty)
    }

    /// Claude may not read a longer text, so what does not fit waits for the next step.
    @Test func moreThanOneHookCanCarryGoesInParts() {
        var talk = working(claude)
        let notes = ["a", "b", "c"].map { String(repeating: $0, count: 4000) }
        for note in notes { talk.send(.say(claude, AgentRemark(note), answering: nil), at: t0) }
        hook(&talk, claude, .toolEnded(read, failed: false), "one")
        #expect(talk.replies["one"] == .say(notes[0] + "\n\n" + notes[1]) && talk.held == [claude])
        hook(&talk, claude, .toolEnded(read, failed: false), "two")
        #expect(talk.replies["two"] == .say(notes[2]) && talk.held.isEmpty)
        #expect(AgentRemark.excess(String(repeating: "a", count: AgentRemark.maximumLetters) + "\n") == 0 && AgentRemark.excess(String(repeating: "a", count: AgentRemark.maximumLetters + 3)) == 3)
    }

    /// Claude waits for the user while a helper works on. What the helper does starts no new turn.
    @Test func aHelperThatWorksOnLeavesTheListeningHook() {
        var talk = working(claude)
        hook(&talk, claude, .finished("The helper is still at it"), after: 5)
        hook(&talk, claude, .listens, "ear", after: 5)
        hook(&talk, claude, .toolStarted(read), isHelper: true, after: 6)
        #expect(talk.replies.isEmpty && talk.session.reach == .wake)
        hook(&talk, claude, .toolEnded(read, failed: false), "helper", isHelper: true, after: 7)
        talk.send(.say(claude, AgentRemark("Now the docs"), answering: nil), at: t0 + 8)
        #expect(talk.replies == ["ear": .say("Now the docs")] && talk.session.remarks.isEmpty)
    }

    /// The hook that listens is there first, and the words come before the end of the turn, whose own hook was let through without them.
    @Test func wordsAtTheEndOfATurnUseTheHookThatListensAlready() {
        var talk = working(claude)
        hook(&talk, claude, .listens, "ear")
        talk.send(.say(claude, AgentRemark("Wait"), answering: nil), at: t0)
        #expect(talk.replies.isEmpty && talk.session.reach == .nextStep)
        hook(&talk, claude, .finished("Done"), carries: false)
        #expect(talk.replies == ["ear": .say("Wait")] && talk.session.remarks.isEmpty)
    }

    /// The question was answered in the agent's own window in the moment of the last answer. What the user wrote here is not lost.
    @Test func ownAnswersNobodyTookWait() {
        let questions = [AgentQuestion(text: "Which?", options: [.init("A")]), AgentQuestion(text: "And?", options: [.init("C")])]
        var talk = working(claude)
        hook(&talk, claude, .asked(.questions(questions, picks: [[], []], position: 0), allow: .once), "ask")
        talk.send(.say(claude, AgentRemark("Neither"), answering: "ask#0"), at: t0)
        talk.send(.say(claude, AgentRemark("D"), answering: "ask#1"), at: t0)
        #expect(talk.replies == ["ask": .answers([["Neither"], ["D"]])] && talk.session.remarks.isEmpty)
        talk.send(.requestGone("ask"), at: t0)
        #expect(talk.session.remarks.map(\.words) == ["My answer to “Which?”: Neither", "My answer to “And?”: D"])
    }

    /// Half of the answers were given here, and then all of them in the agent's own window. Those are the ones that count.
    @Test func anAnswerInTheAgentsOwnWindowReplacesHalfOfOneHere() {
        let questions = [AgentQuestion(text: "Which?", options: [.init("A")]), AgentQuestion(text: "And?", options: [.init("C")])]
        var talk = working(claude)
        hook(&talk, claude, .asked(.questions(questions, picks: [[], []], position: 0), allow: .once), "ask")
        talk.send(.say(claude, AgentRemark("Neither"), answering: "ask#0"), at: t0)
        talk.send(.requestGone("ask"), at: t0)
        #expect(talk.session.requests.isEmpty && talk.session.remarks.isEmpty && talk.held.isEmpty)
    }

    /// A request shows the whole patch, so a line can be from any of its files.
    @Test func aLineOfAPatchBelongsToItsFile() throws {
        let codexForm = "*** Begin Patch\n*** Update File: a.swift\n@@\n-one\n+two\n*** Update File: src/b.swift\n@@\n-three\n+four\n+++ b/c.swift\n*** End Patch"
        let unified = "--- a/a.swift\n+++ b/a.swift\n@@ -1 +1 @@\n-one\n+two\n--- a/src/b.swift\n+++ b/src/b.swift\n@@ -1 +1 @@\n-three\n+four"
        for patch in [codexForm, unified] {
            var diff = try #require(AgentHookProtocol.patch(patch, path: nil))
            diff.lines = patch.components(separatedBy: "\n").map { AgentDiffLine(.context, $0) }
            let owners = zip(diff.lines.map(\.text), diff.owners)
            #expect(owners.first { $0.0 == "+two" }?.1 == nil)
            #expect(owners.first { $0.0 == "+four" }?.1 == "src/b.swift")
            #expect(owners.map(\.1).last == "src/b.swift")
        }
    }

    /// A deleted file has its name only in the line above `/dev/null`, and two files can end with the same name.
    @Test func aDeletedFileAndANamesakeKeepTheirLines() throws {
        let patch = "--- a/src/two.txt\n+++ b/src/two.txt\n@@ -1 +1 @@\n-a\n+b\n--- a/two.txt\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-c\n-d\n--- old/three.txt\n+++ new/three.txt\n@@ -1 +1 @@\n-e\n+f"
        var diff = try #require(AgentHookProtocol.patch(patch, path: nil))
        diff.files = diff.files.map { AgentChangedFile("/p/lilt/" + $0.path) }
        diff.lines = patch.components(separatedBy: "\n").map { AgentDiffLine(.context, $0) }
        let owners = Dictionary(uniqueKeysWithValues: zip(diff.lines.map(\.text), diff.owners).filter { !$0.0.hasPrefix("@@") })
        for (line, file) in [("+b", nil), ("--- a/two.txt", "/p/lilt/two.txt"), ("-c", "/p/lilt/two.txt"), ("-d", "/p/lilt/two.txt"), ("+f", "/p/lilt/new/three.txt")] as [(String, String?)] {
            #expect(owners[line] == .some(file), "\(line)")
        }
    }

    @Test func nothingIsNotSent() {
        var talk = working(claude)
        for words in ["", "  \n "] { talk.send(.say(claude, AgentRemark(words), answering: nil), at: t0) }
        #expect(talk.session.remarks.isEmpty && talk.held.isEmpty)
        #expect(AgentRemark(String(repeating: "a", count: 90_000)).words.count == AgentRemark.maximumLetters)
    }

    // MARK: - On the wire

    private func payload(_ name: String, _ more: [String: Any] = [:]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["session_id": "1", "hook_event_name": name, "tool_name": "Bash", "tool_input": ["command": "ls"]].merging(more) { $1 })
    }

    private func written(_ name: String, _ more: [String: Any] = [:], agent: AgentKind = .claude) throws -> [String: Any] {
        let answer = AgentHookProtocol.decode(AgentHookProtocol.encode(.say("Use \"pnpm\"\nplease")))
        return try #require(JSONSerialization.jsonObject(with: AgentHookProtocol.output(answer, agent: agent, payload: payload(name, more))) as? [String: Any])
    }

    @Test func eachHookGetsTheWordsTheWayItsAgentReadsThem() throws {
        for agent in [AgentKind.claude, .codex] {
            for name in ["PostToolUse", "PostToolUseFailure"] {
                let inner = try #require(try written(name, agent: agent)["hookSpecificOutput"] as? [String: String])
                #expect(inner["hookEventName"] == name)
                #expect(inner["additionalContext"]?.hasSuffix("Use \"pnpm\"\nplease") == true && inner["additionalContext"]?.contains("The user wrote this") == true)
            }
            let stop = try written("Stop", agent: agent)
            #expect(stop["decision"] as? String == "block" && (stop["reason"] as? String)?.hasSuffix("please") == true)
            let request = try #require(try written("PermissionRequest", agent: agent)["hookSpecificOutput"] as? [String: Any])
            let decision = try #require(request["decision"] as? [String: String])
            #expect(decision == ["behavior": "deny", "message": "The user said no, and wrote:\nUse \"pnpm\"\nplease"])
        }
    }

    @Test func onlyTheHooksWhoseOutputIsReadCarryWords() throws {
        func carries(_ name: String, _ more: [String: Any] = [:], agent: AgentKind = .claude) throws -> Bool {
            let message = try #require(AgentHookProtocol.message(agent: agent, payload: payload(name, more), folder: "/p", place: [:], process: nil))
            return try #require(AgentHookProtocol.parse(data: message)).canCarryWords
        }
        for name in ["PostToolUse", "PostToolUseFailure", "Stop"] {
            #expect(try carries(name))
            #expect(try carries(name, agent: .codex))
            #expect(try !carries(name, agent: .gemini))
        }
        for name in ["PreToolUse", "UserPromptSubmit", "SubagentStop", "StopFailure", "SessionEnd", "PermissionRequest"] { #expect(try !carries(name)) }
        #expect(try !carries("PostToolUse", ["agent_id": "helper"]))
    }

    @Test func theHookThatStaysIsReadAsOneThatListens() throws {
        let message = try #require(AgentHookProtocol.message(agent: .claude, payload: payload("Stop", ["background_tasks": []]), folder: "/p", place: [:], process: 7, listens: true))
        let event = try #require(AgentHookProtocol.parse(data: message))
        #expect(event.kind == .listens && event.isBlocking && !event.canCarryWords)
        // Claude's older versions would wait for it. They do not send this field.
        #expect(AgentHookProtocol.canBeWoken(try payload("Stop", ["background_tasks": []])))
        #expect(!AgentHookProtocol.canBeWoken(try payload("Stop")))
    }

    /// Only Claude can be woken. Its command goes in as a second one at the end of a turn, and out with the first.
    @Test func onlyClaudeGetsTheHookThatStays() throws {
        let mine: [String: Any] = ["hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]]]
        for target in AgentHookTarget.allCases where target != .opencode {
            let new = AgentHookInstaller.installed(target, in: mine, command: "/x/lilt hook --agent \(target.argument)")
            let text = String(decoding: try JSONSerialization.data(withJSONObject: new, options: .withoutEscapingSlashes), as: UTF8.self)
            #expect(text.contains("--listen") == (target == .claude) && text.contains("asyncRewake") == (target == .claude))
            #expect(JSONText.isSame(AgentHookInstaller.removed(target, from: new)["hooks"] as Any, mine["hooks"] as Any), "\(target)")
        }
    }
}
