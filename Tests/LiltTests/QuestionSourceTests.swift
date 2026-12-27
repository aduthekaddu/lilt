import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// Questions from `lilt ask` against the real island model and views. The asking process is a
/// real one. Nothing is posted to other processes except in the test that says so.
@Suite("Questions on the island", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct QuestionSourceTests {
    /// The process that asks.
    private final class Asker {
        let process = Process()

        init() throws {
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["60"]
            try process.run()
        }

        var pid: Int32 { process.processIdentifier }

        func end() {
            process.terminate()
            process.waitUntilExit()
        }

        deinit { process.terminate() }
    }

    private final class Replies {
        var sent: [(outcome: CommandReply.Outcome, request: String)] = []
        var now: TimeInterval = 100
    }

    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let source = QuestionSource()
    private let replies = Replies()
    private let asker: Asker

    init() throws {
        asker = try Asker()
        source.reply = { [replies] in replies.sent.append(($0, $1)) }
        let host = ActivityHost(controller: controller)
        host.uptime = { [replies] in replies.now }
        source.start(host)
    }

    private func ask(_ title: String = "Deploy?", symbol: String? = nil, request: String = UUID().uuidString,
                     process: Int32? = nil) throws -> (outcome: CommandReply.Outcome, id: ActivityID, request: String) {
        let payload = try QuestionRequest(title: title, symbol: symbol, buttons: ["Yes", "No"], process: process ?? asker.pid).encoded()
        return (source.handle(payload, request: request), QuestionRequest.activityID(for: request), request)
    }

    /// As the app hands on a press on a button of `id`.
    private func press(_ index: Int, on id: ActivityID) {
        guard let target = ActivityActionRouting.resolve(activity: id, action: "\(index)", in: controller.model.activities) else { return }
        source.perform(target.action.id, on: target.activity)
    }

    private func isRefused(_ outcome: CommandReply.Outcome) -> Bool {
        if case .refused = outcome { true } else { false }
    }

    private var peeking: ActivityID? {
        if case .peek(let activity, _) = controller.state.presentation { activity.id } else { nil }
    }

    @Test func aPressAnswersOnce() throws {
        defer { source.stop() }
        let question = try ask()
        #expect(question.outcome == .asking(process: ProcessInfo.processInfo.processIdentifier))
        #expect(peeking == question.id)
        replies.now += 1
        press(1, on: question.id)
        #expect(replies.sent.map(\.outcome) == [.pressed(1)])
        #expect(replies.sent.map(\.request) == [question.request])
        #expect(controller.model.activities[question.id] == nil)
        // The button is still under the pointer as it fades.
        press(0, on: question.id)
        source.perform("0", on: question.id)
        source.dismiss(question.id)
        #expect(replies.sent.count == 1)
    }

    @Test func closingItFromItsPageIsNoAnswer() throws {
        defer { source.stop() }
        let question = try ask()
        source.dismiss(question.id)
        #expect(replies.sent.map(\.outcome) == [.dismissed])
        #expect(controller.model.activities.isEmpty)
    }

    /// Interrupted, killed or crashed: the kernel reports each in the same way.
    @Test func theQuestionLeavesWithTheProcessThatAsks() async throws {
        defer { source.stop() }
        let question = try ask()
        asker.end()
        while controller.model.activities[question.id] != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.state.presentation == .dormant)
        #expect(replies.sent.isEmpty)
    }

    /// The next question's button is where the pressed one was.
    @Test func theSecondHalfOfADoubleClickDoesNotAnswerTheNextQuestion() throws {
        defer { source.stop() }
        let deploy = try ask("Deploy?")
        let delete = try ask("Delete the old one?")
        replies.now += 10
        press(0, on: deploy.id)
        #expect(peeking == delete.id)
        replies.now += 0.2
        press(0, on: delete.id)
        #expect(replies.sent.count == 1)
        #expect(peeking == delete.id)
        replies.now += 0.5
        press(0, on: delete.id)
        #expect(replies.sent.map(\.request) == [deploy.request, delete.request])
    }

    enum WayToLeave: CaseIterable { case putAway, pageCloses }

    /// Its Eject button was there a moment ago.
    @Test(arguments: WayToLeave.allCases)
    func aPressAimedAtWhatWasInFrontIsNotAnAnswer(way: WayToLeave) throws {
        defer { source.stop() }
        let eject = GenericContent(title: "Backup", symbol: "externaldrive", actions: [ActivityAction(id: "eject", title: "Eject", symbol: nil)])
        controller.send(.upsert(Activity(id: "drive", source: "test", priority: .active, content: .generic(eject), startedAt: Date(),
                                         holdsPeek: way == .putAway), alert: true))
        if way == .pageCloses { controller.send(.selectPage(.activity("drive"))); controller.send(.command(.expand)) }
        let question = try ask()
        try #require(peeking != question.id)
        replies.now += 5
        switch way {
        case .putAway: controller.send(.dismissPeek)
        case .pageCloses: controller.send(.command(.collapse))
        }
        try #require(peeking == question.id)
        replies.now += 0.1
        press(0, on: question.id)
        #expect(replies.sent.isEmpty)
        replies.now += 0.5
        press(0, on: question.id)
        #expect(replies.sent.map(\.outcome) == [.pressed(0)])
    }

    /// As when a full-screen app goes away.
    @Test func aPressAsTheHiddenIslandComesBackIsNotAnAnswer() throws {
        defer { source.stop() }
        controller.send(.suppress(.fullscreen, true))
        let question = try ask()
        replies.now += 5
        controller.send(.suppress(.fullscreen, false))
        try #require(peeking == question.id)
        press(0, on: question.id)
        #expect(replies.sent.isEmpty)
        replies.now += 0.5
        press(0, on: question.id)
        #expect(replies.sent.map(\.outcome) == [.pressed(0)])
    }

    /// The same buttons, only on the page now.
    @Test func openingItsPageDoesNotHoldUpItsButtons() throws {
        defer { source.stop() }
        let question = try ask()
        replies.now += 5
        controller.send(.clicked)
        #expect(controller.model.expansion.page == .activity(question.id))
        press(0, on: question.id)
        #expect(replies.sent.map(\.outcome) == [.pressed(0)])
    }

    /// It was aimed at whatever the question covered.
    @Test func anotherQuestionThatLeavesDoesNotHoldUpTheOneOnScreen() async throws {
        defer { source.stop() }
        let shown = try ask("First?"), other = try Asker()
        let waiting = try ask("Second?", process: other.pid)
        replies.now += 5
        other.end()
        for _ in 0..<200 where controller.model.activities[waiting.id] != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(controller.model.activities[waiting.id] == nil)
        press(0, on: shown.id)
        #expect(replies.sent.map(\.0) == [.pressed(0)])
    }

    /// VoiceOver offers the answers on the closed island too, once the pop-up has been put away.
    @Test func aQuestionPutAwayIsAnsweredFromTheClosedIsland() throws {
        defer { source.stop() }
        let question = try ask()
        controller.send(.dismissPeek)
        try #require(peeking == nil && !controller.model.isExpanded)
        #expect(controller.model.activities[question.id]?.actions.isEmpty == false)
        replies.now += 0.5
        press(0, on: question.id)
        #expect(replies.sent.map(\.outcome) == [.pressed(0)])
    }

    /// Both have been put away, and the other one's answers take the place of the pressed one's.
    @Test func aSecondPressOnTheClosedIslandDoesNotAnswerTheNextQuestion() throws {
        defer { source.stop() }
        let asked = [try ask("First?"), try ask("Second?")]
        controller.send(.dismissPeek)
        controller.send(.dismissPeek)
        try #require(peeking == nil && !controller.model.isExpanded)
        let shown = try #require(asked.first { $0.id == controller.model.activities.primary?.id })
        let next = try #require(asked.first { $0.id != shown.id })
        replies.now += 5
        press(0, on: shown.id)
        press(0, on: next.id)
        #expect(replies.sent.map(\.request) == [shown.request])
        replies.now += 0.5
        press(0, on: next.id)
        #expect(replies.sent.map(\.request) == [shown.request, next.request])
    }

    /// The first half of the double click opened the page, and only that put a button under the pointer.
    @Test func aDoubleClickOnTheClosedIslandIsNotAnAnswer() throws {
        defer { source.stop() }
        let question = try ask()
        controller.send(.dismissPeek)
        replies.now += 5
        controller.send(.clicked)
        try #require(controller.model.expansion.page == .activity(question.id))
        press(0, on: question.id)
        #expect(replies.sent.isEmpty)
        replies.now += 0.5
        press(0, on: question.id)
        #expect(replies.sent.map(\.outcome) == [.pressed(0)])
    }

    @Test func aPressAsTheQuestionComesIsNotAnAnswer() throws {
        defer { source.stop() }
        let question = try ask()
        replies.now += 0.1
        press(0, on: question.id)
        #expect(replies.sent.isEmpty)
        #expect(peeking == question.id)
    }

    @Test func whatCannotBeAskedIsRefused() throws {
        defer { source.stop() }
        #expect(isRefused(source.handle("{}", request: UUID().uuidString)))
        #expect(isRefused(source.handle("", request: UUID().uuidString)))
        #expect(isRefused(try ask(" ").outcome))
        #expect(isRefused(try ask(process: Int32.max).outcome))
        #expect(controller.model.activities.isEmpty)

        let first = try ask()
        #expect(isRefused(try ask(request: first.request).outcome))
        for _ in 1..<QuestionSource.maximumQuestions { #expect(!isRefused(try ask().outcome)) }
        #expect(isRefused(try ask().outcome))
        #expect(controller.model.activities.count == QuestionSource.maximumQuestions)
        source.dismiss(first.id)
        #expect(!isRefused(try ask().outcome))
    }

    @Test func aSymbolThatMacOSDoesNotHaveIsReplacedWithAWarning() throws {
        defer { source.stop() }
        guard case .asking(_, let warning?) = try ask(symbol: "paperplan").outcome else { Issue.record("no warning"); return }
        #expect(warning.contains("'paperplan'"))
    }

    /// The whole way round, through the notification the command posts.
    @Test func aPostedQuestionIsAnsweredUnderItsOwnId() async throws {
        defer { source.stop() }
        source.reply = { CommandReply.post($0, to: $1) }
        let request = UUID().uuidString
        let heard = Task { @MainActor in
            var outcomes: [CommandReply.Outcome] = []
            for await note in DistributedNotificationCenter.default().notifications(named: Notification.Name(CommandReply.notificationName)) {
                guard note.object as? String == request, let outcome = CommandReply.outcome(in: note.userInfo) else { continue }
                outcomes.append(outcome)
                if outcomes.count == 1 {
                    replies.now += 1
                    press(0, on: QuestionRequest.activityID(for: request))
                } else { break }
            }
            return outcomes
        }
        try await Task.sleep(for: .milliseconds(50))
        let own = ProcessInfo.processInfo.processIdentifier
        let payload = try QuestionRequest(title: "Deploy?", buttons: ["Yes", "No"], process: asker.pid).encoded()
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(QuestionRequest.notificationName), object: nil,
            userInfo: [CommandAddress.key: Int(own), CommandReply.requestKey: request, ExternalActivityRequest.payloadKey: payload],
            deliverImmediately: true)
        #expect(await heard.value == [.asking(process: own), .pressed(0)])
    }

    /// A press reaches a button in the peek and opens the island everywhere else on it.
    @Test func everyButtonOfThePeekTakesPresses() throws {
        _ = NSApplication.shared
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        defer {
            source.stop()
            window.panel.contentView = nil
            window.panel.close()
        }
        let question = try ask()
        window.host.layoutSubtreeIfNeeded()
        let activity = try #require(controller.model.activities[question.id])
        let frames = controller.layout.peekActionFrames(for: activity)
        #expect(frames.count == 2)
        func taker(x: Double, y: Double) -> NSView? {
            window.host.hitTest(NSPoint(x: window.host.bounds.midX + x, y: window.host.bounds.maxY - y))
        }
        for frame in frames {
            let view = taker(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
            #expect(view != nil && view !== window.host)
        }
        #expect(taker(x: 0, y: 50) === window.host)
        #expect(taker(x: 0, y: 200) == nil)
    }

    /// SwiftUI gives its focus only in the active app, which Lilt never is, so the panel's own keys
    /// reach the buttons.
    @Test func theKeyboardReachesTheButtonsOfTheOpenIsland() throws {
        _ = NSApplication.shared
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        controller.onAction = { [source] id, action in source.perform(action, on: id) }
        defer {
            source.stop()
            controller.send(.command(.collapse))
            window.panel.contentView = nil
            window.panel.close()
        }
        let tab = IslandKeyChord(code: 48), enter = IslandKeyChord(code: 36)
        let question = try ask()
        replies.now += 1
        // Closed, no key is for the buttons.
        #expect(window.panel.onKey?(enter) == false)
        controller.send(.command(.expand))
        #expect(window.panel.onKey?(enter) == true)
        #expect(replies.sent.isEmpty)
        #expect(window.panel.onKey?(tab) == true)
        #expect(controller.state.selectedAction == "0")
        #expect(window.panel.onKey?(tab) == true)
        #expect(window.panel.onKey?(IslandKeyChord(code: IslandKeyChord.escapeCode)) == false)
        #expect(window.panel.onKey?(enter) == true)
        #expect(replies.sent.map(\.outcome) == [.pressed(1)])
        #expect(controller.model.activities[question.id] == nil)
        // Home has no buttons, so its keys go where they always went.
        #expect(window.panel.onKey?(tab) == false)
    }
}

/// Commands shown by `lilt run`, against the island's model.
@Suite("Commands on the island", .timeLimit(.minutes(1)))
@MainActor
struct CommandRunTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let receiver = ExternalActivityReceiver()
    private let id: ActivityID = "ext:run/a"

    init() { receiver.start(ActivityHost(controller: controller)) }

    /// A shell that runs `script` once `go` is called.
    private struct Command {
        let process = Process()
        private let input = Pipe()

        init(_ script: String) throws {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "read line; \(script)"]
            process.standardInput = input
            try process.run()
        }

        func go() { input.fileHandleForWriting.write(Data("\n".utf8)) }
    }

    private func show(_ process: Int32) throws -> CommandReply.Outcome {
        receiver.handle(try ExternalActivityRequest(action: .run, id: "a", client: "run", title: "make", subtitle: "Running",
                                                    symbol: "terminal", process: process).encoded())
    }

    private var shown: GenericContent? {
        if case .generic(let content) = controller.model.activities[id]?.content { content } else { nil }
    }

    @Test(arguments: [("exit 0", "Done in"), ("exit 3", "Failed after"), ("kill -INT $$", "Stopped after")])
    func aCommandShowsWhileItRunsAndThenPeeksWithItsResult(script: String, result: String) async throws {
        defer { receiver.stop() }
        let command = try Command(script)
        #expect(try show(command.process.processIdentifier) == .accepted())
        // Whoever typed it needs no peek to know that it runs.
        #expect(controller.state.presentation.kind == .compact)
        #expect(shown?.subtitle == "Running")
        #expect(controller.model.activities[id]?.expiresAt == nil)
        command.go()
        while shown?.subtitle == "Running" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shown?.subtitle?.hasPrefix(result) == true)
        #expect(controller.state.presentation.kind == .peek)
        #expect(controller.model.activities[id]?.expiresAt != nil)
    }

    @Test func aCommandTheUserClosedStaysClosed() async throws {
        defer { receiver.stop() }
        let command = try Command("exit 0")
        _ = try show(command.process.processIdentifier)
        controller.send(.end(id))
        command.go()
        command.process.waitUntilExit()
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.model.activities.isEmpty)
    }

    @Test func aCommandThatIsNotRunningIsNotShown() throws {
        defer { receiver.stop() }
        guard case .refused = try show(Int32.max) else { Issue.record("shown"); return }
        guard case .refused = receiver.handle(#"{"action":"run","id":"a","client":"run","title":"make"}"#) else { Issue.record("shown"); return }
        #expect(controller.model.activities.isEmpty)
    }
}
