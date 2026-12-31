import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let request = "2B0E5C0A-7C8B-4F55-9C3E-0E1B6A3E7C11"

@Suite("A question from a script")
struct QuestionRequestTests {
    private func question(_ title: String = "Deploy to production?", subtitle: String? = nil, buttons: [String] = ["Yes", "No"]) -> QuestionRequest {
        QuestionRequest(title: title, subtitle: subtitle, buttons: buttons, process: 42)
    }

    @Test func itBecomesAnActivityWhosePeekStaysAndOffersEveryButton() throws {
        let sent = question(subtitle: "3 commits", buttons: ["Yes", " No ", "Later"])
        let activity = try QuestionRequest.decode(sent.encoded()).activity(for: request, now: now)
        #expect(activity.id == ActivityID("question:\(request)"))
        #expect(activity.holdsPeek)
        #expect(!activity.isExternal)
        #expect(activity.peekAnswers.map(\.title) == ["Yes", "No", "Later"])
        #expect(activity.actions.map(\.id) == ["0", "1", "2"])
        // The button beside a peek's text is for activities with one thing to do.
        #expect(activity.peekAction == nil)
        guard case .generic(let content) = activity.content else { Issue.record("not generic"); return }
        #expect(content.title == "Deploy to production?")
        #expect(content.subtitle == "3 commits")
    }

    @Test(arguments: [[], ["1", "2", "3", "4"], [""], ["Yes", " \n"], [String(repeating: "a", count: 25)]])
    func buttonsThatDoNotFitAreRefused(buttons: [String]) {
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try question(buttons: buttons).activity(for: request, now: now) }
    }

    @Test func theLongestLabelIsTaken() throws {
        let label = String(repeating: "a", count: QuestionRequest.maximumLabelLength)
        #expect(try question(buttons: [label]).activity(for: request, now: now).actions.map(\.title) == [label])
    }

    @Test func theWordsHaveTheLimitsOfAnyActivity() {
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try question(" ").activity(for: request, now: now) }
        #expect(throws: ExternalActivityRequest.ValidationError.self) {
            try question(String(repeating: "a", count: 81)).activity(for: request, now: now)
        }
        let huge = question("a" + String(repeating: "\u{0301}", count: 5000))
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try huge.encoded() }
        // Nor does a payload that another program made get in.
        let payload = String(decoding: try! JSONEncoder().encode(huge), as: UTF8.self)
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try QuestionRequest.decode(payload) }
    }

    /// Room for whole words, and every button inside the island, clear of the others.
    @Test(arguments: 1...3)
    func thePeekGrowsForItsRowOfButtons(count: Int) throws {
        let layout = IslandLayout(notch: NotchMetrics(width: 185, height: 32, hasNotch: true))
        let activity = try question(buttons: Array(["Yes", "No", "Later"].prefix(count))).activity(for: request, now: now)
        let island = layout.geometry(for: .peek(activity))
        let frames = layout.peekActionFrames(for: activity)
        #expect(frames.count == count)
        #expect(island.height > layout.notch.height + 48)
        #expect(frames.allSatisfy { $0.x >= -island.width / 2 + IslandLayout.peekInset && $0.x + $0.width <= island.width / 2 - IslandLayout.peekInset })
        #expect(frames.allSatisfy { $0.y >= layout.notch.height + IslandLayout.peekDetailHeight && $0.y + $0.height < island.height })
        for (left, right) in zip(frames, frames.dropFirst()) { #expect(left.x + left.width < right.x) }
        let first = try #require(frames.first), last = try #require(frames.last)
        #expect(abs(first.x + last.x + last.width) < 0.001)
    }

    /// The rest of its row stays free to open the island.
    @Test func aButtonAloneDoesNotFillTheRow() throws {
        let layout = IslandLayout(notch: NotchMetrics(width: 185, height: 32, hasNotch: true))
        func width(_ buttons: [String]) throws -> Double {
            try #require(layout.peekActionFrames(for: try question(buttons: buttons).activity(for: request, now: now)).first).width
        }
        #expect(try width(["OK"]) == width(["Yes", "No"]))
    }
}

@Suite("Waiting for the answer to a question")
struct QuestionWaitTests {
    private func end(buttons: Int = 2, listeners: Int? = 1, _ events: QuestionWait.Event...) -> QuestionWait.End? {
        var wait = QuestionWait(buttons: buttons, listeners: listeners)
        for event in events { if let end = wait.hear(event) { return end } }
        return nil
    }

    @Test func itLastsUntilTheUserAnswers() {
        #expect(end(.reply(.asking(process: 7)), .replyOverdue) == nil)
        #expect(end(.reply(.asking(process: 7)), .replyOverdue, .reply(.pressed(1))) == .pressed(1))
        #expect(end(.reply(.asking(process: 7)), .reply(.dismissed)) == .dismissed)
    }

    /// Another Lilt may show it, and has until its answer is overdue to say so.
    @Test func aLiltThatQuitsEarlyDoesNotEndItForTheOthers() {
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .liltEnded(7)) == nil)
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .liltEnded(7), .reply(.asking(process: 8)), .replyOverdue) == nil)
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .liltEnded(7), .reply(.asking(process: 8)), .reply(.pressed(0))) == .pressed(0))
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .liltEnded(7), .replyOverdue) == .liltEnded)
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .liltEnded(7), .reply(.refused(reason: "full"))) == .liltEnded)
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .replyOverdue, .liltEnded(7)) == .liltEnded)
    }

    @Test(arguments: [-1, 2, 99])
    func aButtonTheQuestionDoesNotHaveIsNoAnswer(index: Int) {
        #expect(end(.reply(.asking(process: 7)), .reply(.pressed(index))) == nil)
    }

    @Test func aLiltThatSaysNothingEndsIt() {
        #expect(end(.replyOverdue) == .noReply)
        #expect(end(.reply(.refused(reason: "full"))) == .refused("full"))
    }

    /// Nobody knows how many Lilts there are, so one that refuses may not be the only one.
    @Test func aRefusalWaitsWhileAnotherLiltMayAsk() {
        let listeners = LiltAudience.unknown.listeners
        #expect(end(listeners: listeners, .reply(.refused(reason: "full"))) == nil)
        #expect(end(listeners: listeners, .reply(.refused(reason: "full")), .reply(.asking(process: 8)), .replyOverdue) == nil)
        #expect(end(listeners: listeners, .reply(.refused(reason: "full")), .reply(.asking(process: 8)), .reply(.pressed(0))) == .pressed(0))
        #expect(end(listeners: listeners, .reply(.refused(reason: "full")), .replyOverdue) == .refused("full"))
    }

    @Test func itLastsWhileAnyLiltStillAsks() {
        #expect(end(.reply(.asking(process: 7)), .liltEnded(7)) == .liltEnded)
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .reply(.asking(process: 8)), .liltEnded(7)) == nil)
        #expect(end(listeners: 2, .reply(.asking(process: 7)), .reply(.asking(process: 8)), .liltEnded(7), .liltEnded(8)) == .liltEnded)
        #expect(end(listeners: 2, .reply(.refused(reason: "full")), .reply(.asking(process: 8)), .replyOverdue) == nil)
        // One refused and the other never spoke.
        #expect(end(listeners: 2, .reply(.refused(reason: "full")), .replyOverdue) == .refused("full"))
    }
}

@Suite("lilt ask")
struct AskCommandTests {
    private struct Asked {
        var question: LiltCommand.Question?
        var report: LiltCommand.Report?
        var refusal: LiltCommand.Refusal?
    }

    private func ask(_ arguments: String..., lookup: LiltLookup = .known([7]), end: QuestionWait.End = .dismissed) throws -> Asked {
        let parsed = try CommandLineOptions.parse(["ask"] + arguments)
        try parsed.checkOptions()
        var asked = Asked()
        do {
            asked.report = try LiltCommand.ask(parsed, process: 42, target: nil, lookup: { lookup }, now: now) {
                asked.question = $0
                return end
            }
        } catch {
            asked.refusal = error
        }
        return asked
    }

    private func sent(_ asked: Asked) throws -> QuestionRequest {
        let delivery = try #require(asked.question?.delivery)
        #expect(delivery.name == QuestionRequest.notificationName)
        return try QuestionRequest.decode(#require(delivery.userInfo[ExternalActivityRequest.payloadKey]))
    }

    @Test func itSendsWhatTheScriptSaid() throws {
        let asked = try ask("Deploy?", "--button", "Yes", "--button", "No", "--subtitle", "3 commits", "--symbol", "paperplane",
                            "--accent", "#FF9F0A", "--timeout", "5m")
        #expect(try sent(asked) == QuestionRequest(title: "Deploy?", subtitle: "3 commits", symbol: "paperplane", accent: "#FF9F0A",
                                                   buttons: ["Yes", "No"], process: 42))
        #expect(asked.question?.timeout == 300)
        #expect(asked.question?.listeners == 1)
    }

    @Test func withoutButtonsThereIsOK() throws {
        let asked = try ask("Backup finished", end: .pressed(0))
        #expect(try sent(asked).buttons == ["OK"])
        #expect(asked.question?.timeout == nil)
        #expect(asked.report == LiltCommand.Report(output: "OK"))
    }

    /// The label is printed as the script wrote it, so the script can compare it.
    @Test func theFirstButtonIsZeroAndAnyOtherIsOne() throws {
        let buttons = ["--button", "Yes", "--button", " No", "--button", "Later"]
        func report(_ index: Int) throws -> LiltCommand.Report? {
            try ask("Deploy?", buttons[0], buttons[1], buttons[2], buttons[3], buttons[4], buttons[5], end: .pressed(index)).report
        }
        #expect(try report(0) == LiltCommand.Report(output: "Yes", status: 0))
        #expect(try report(1) == LiltCommand.Report(output: " No", status: 1))
        #expect(try report(2) == LiltCommand.Report(output: "Later", status: 1))
    }

    @Test(arguments: [QuestionWait.End.dismissed, .timedOut, .liltEnded, .refused("full"), .noReply])
    func noAnswerIsNeverMistakenForOne(end: QuestionWait.End) throws {
        let asked = try ask("Deploy?", "--button", "Yes", "--button", "No", "--timeout", "10s", end: end)
        #expect(asked.report == nil)
        #expect(asked.refusal?.status == 3)
        #expect(asked.refusal?.message.isEmpty == false)
    }

    /// Status 1 would read as "No".
    @Test func withoutLiltThereIsNoAnswer() throws {
        let asked = try ask("Deploy?", lookup: .known([]))
        #expect(asked.question == nil)
        #expect(asked.refusal?.status == 3)
    }

    @Test(arguments: [[], ["Deploy", "it?"], [" "], ["Deploy?", "--button", ""], ["Deploy?", "--timeout", "soon"], ["Deploy?", "--timeout", "0"],
                      ["Deploy?", "--accent", "red"]])
    func aWrongQuestionIsNotAsked(arguments: [String]) throws {
        let parsed = try CommandLineOptions.parse(["ask"] + arguments)
        #expect { try LiltCommand.ask(parsed, process: 42, target: nil, lookup: { .known([7]) }, now: now) { _ in .pressed(0) } } throws: {
            ($0 as? LiltCommand.Refusal)?.status == LiltCommand.usageStatus
        }
    }

    @Test func buttonsBelongToAskOnly() throws {
        #expect(throws: CommandLineOptions.Problem.unknownOption("button")) {
            try CommandLineOptions.parse(["open", "--button", "Yes"]).checkOptions()
        }
    }
}

@Suite("lilt run")
struct RunCommandTests {
    private func announce(_ arguments: [String], lookup: LiltLookup = .known([7]), answer: CommandReply.Outcome? = .accepted())
        throws -> (request: ExternalActivityRequest?, warning: String?) {
        let parsed = try CommandLineOptions.parse(["run"] + arguments)
        try parsed.checkOptions()
        var payload: String?
        let warning = try LiltCommand.announceRun(parsed, process: 42, target: nil, lookup: { lookup }, now: now) { delivery, _ in
            payload = delivery.userInfo[ExternalActivityRequest.payloadKey]
            return answer
        }
        return (try payload.map(ExternalActivityRequest.decode), warning)
    }

    @Test func itNamesTheCommandAndTheProcess() throws {
        let plain = try #require(try announce(["--", "/usr/bin/make", "test"]).request)
        #expect(plain.action == .run)
        #expect(plain.title == "make")
        #expect(plain.process == 42)
        let titled = try #require(try announce(["--title", "Tests", "--symbol", "hammer", "--", "make"]).request)
        #expect(titled.title == "Tests")
        #expect(titled.symbol == "hammer")
    }

    @Test func twoRunsAreTwoActivities() throws {
        let ids = try (0..<2).map { _ in try announce(["--", "make"]).request?.activityID() }
        #expect(ids[0] != ids[1])
    }

    @Test func everythingAfterTheDashesBelongsToTheCommand() throws {
        let parsed = try CommandLineOptions.parse(["--pid", "7", "run", "--title", "T", "--", "git", "--pid", "x", "--", "--help", ""])
        #expect(parsed.command == ["git", "--pid", "x", "--", "--help", ""])
        #expect(parsed.pid == 7)
        #expect(!parsed.wantsHelp)
        // Other commands keep the word they always had.
        #expect(try CommandLineOptions.parse(["timer", "5m", "--", "Tea"]).positional == ["timer", "5m", "--", "Tea"])
    }

    /// The command's own name never stops it, however odd.
    @Test(arguments: [("", "Command"), (" ", "Command"), ("/", "/"), (String(repeating: "x", count: 200), String(repeating: "x", count: 80))])
    func aNameThatIsNoTitleIsMadeToFit(name: String, title: String) throws {
        #expect(try announce(["--", name]).request?.title == title)
    }

    @Test func nothingLiltDoesStopsTheCommand() throws {
        #expect(try announce(["--", "make"], lookup: .known([])).request == nil)
        #expect(try announce(["--", "make"], lookup: .known([])).warning?.contains("not running") == true)
        #expect(try announce(["--", "make"], answer: nil).warning == nil)
        #expect(try announce(["--", "make"], answer: .refused(reason: "full")).warning == "full")
    }

    @Test(arguments: [[], ["--"], ["make"], ["make", "--", "test"], ["--title", " ", "--", "make"]])
    func aWrongCommandIsRefused(arguments: [String]) {
        #expect(throws: LiltCommand.Refusal.self) { try announce(arguments) }
    }

    @Test(arguments: [
        (ProcessEnd.exited(0), 12.0, "Done in 12 s", "checkmark.circle.fill"),
        (.exited(3), 0.42, "Failed after 0.4 s (status 3)", "xmark.circle.fill"),
        (.signaled(15), 185, "Stopped after 3 min 5 s (signal 15)", "xmark.circle.fill"),
        (.exited(0), 7_800, "Done in 2 h 10 min", "checkmark.circle.fill"),
        (.exited(0), 59.97, "Done in 1 min 0 s", "checkmark.circle.fill"),
    ])
    func theResultSaysHowItEndedAndLeaves(end: ProcessEnd, duration: TimeInterval, subtitle: String, symbol: String) throws {
        let request = ExternalActivityRequest(action: .run, id: "a", client: "run", title: "make", subtitle: "Running", symbol: "terminal", process: 42)
        let running = try request.activity(now: now)
        #expect(running.expiresAt == nil)
        let result = CommandRun.result(of: running, end: end, after: duration, now: now)
        guard case .generic(let content) = result.content else { Issue.record("not generic"); return }
        #expect(result.id == running.id)
        #expect(content.title == "make")
        #expect(content.subtitle == subtitle)
        #expect(content.symbol == symbol)
        #expect(result.expiresAt == now + CommandRun.resultDuration)
    }
}

/// Real processes, none of them watched by its parent.
@Suite("Watching a process", .timeLimit(.minutes(1)))
struct ProcessWatchTests {
    /// Starts a shell that waits for a line, watches it, then lets it go on.
    private func end(of script: String) async throws -> ProcessEnd {
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read line; \(script)"]
        process.standardInput = input
        try process.run()
        var watch: ProcessWatch?
        let end = await withCheckedContinuation { continuation in
            watch = ProcessWatch(process.processIdentifier) { continuation.resume(returning: $0) }
            if watch == nil { continuation.resume(returning: .exited(-1)) }
            input.fileHandleForWriting.write(Data("\n".utf8))
        }
        withExtendedLifetime(watch) {}
        return end
    }

    @Test func itTellsHowTheProcessEnded() async throws {
        #expect(try await end(of: "exit 0") == .exited(0))
        #expect(try await end(of: "exit 3") == .exited(3))
        #expect(try await end(of: "kill -TERM $$") == .signaled(SIGTERM))
        // It goes on being the same process as another program.
        #expect(try await end(of: "exec /bin/sh -c 'exit 5'") == .exited(5))
    }

    @Test func thereIsNothingToWatchWithoutAProcess() throws {
        let process = try Process.run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
        process.waitUntilExit()
        for pid in [process.processIdentifier, 0, -1, Int32.max] {
            #expect(ProcessWatch(pid) { _ in } == nil)
        }
        // Another user's.
        #expect(ProcessWatch(1) { _ in } == nil)
    }
}
