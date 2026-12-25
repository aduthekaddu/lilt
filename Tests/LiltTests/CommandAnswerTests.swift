import AppKit
import Testing
@testable import Lilt
import LiltCore

/// What Lilt answers to requests from the `lilt` command, and what the island shows after them.
/// One at a time: every receiver alive in this process hears a request posted to it.
@Suite("Answers to the lilt command", .serialized)
@MainActor
struct CommandAnswerTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let timers = TimerSource()
    private let external = ExternalActivityReceiver()
    private let commands: CommandReceiver

    init() {
        let host = ActivityHost(controller: controller)
        timers.start(host)
        external.start(host)
        commands = CommandReceiver(controller: controller, timers: timers)
    }

    /// What `lilt activity <arguments>` sends, handed to the receiver.
    private func activity(_ arguments: String...) throws -> CommandReply.Outcome {
        let parsed = try CommandLineOptions.parse(arguments)
        var payload = ""
        try ActivityCommand.run(action: parsed.positional[0], id: parsed.positional[1], options: parsed.options, now: Date()) {
            payload = $0
        }
        return external.handle(payload)
    }

    private func refusal(_ outcome: CommandReply.Outcome) -> String? {
        if case .refused(let reason) = outcome { reason } else { nil }
    }

    @Test func aRequestThatWorkedIsAccepted() throws {
        #expect(commands.handle("expand") == .accepted())
        #expect(controller.model.isExpanded)
        #expect(commands.handle("timer:300:Tea") == .accepted())
        #expect(timers.count == 1)
        #expect(try activity("start", "build", "--title", "Building") == .accepted())
        #expect(controller.model.activities["ext:cli/build"] != nil)
        #expect(try activity("end", "build") == .accepted())
        #expect(controller.model.activities["ext:cli/build"] == nil)
    }

    @Test func aRequestLiltCannotUseIsRefusedWithAReason() {
        #expect(refusal(commands.handle("dance")) != nil)
        #expect(refusal(commands.handle("timer:0:Tea")) != nil)
        #expect(refusal(external.handle("{}")) != nil)
        #expect(refusal(external.handle(#"{"action":"upsert","id":"build"}"#)) == "title: required")
        #expect(timers.count == 0)
    }

    @Test func timersAreListedWithTheirTimeAndState() throws {
        #expect(commands.handle("timers") == .timers([]))
        _ = commands.handle("timer:300:Tea")
        _ = commands.handle("timer:5400:Deep work")
        _ = try activity("start", "build", "--title", "Building")
        timers.toggle("timer.2")
        #expect(commands.handle("timers") == .timers([
            .init(id: "timer.1", label: "Tea", remainingSeconds: 300, state: .running),
            .init(id: "timer.2", label: "Deep work", remainingSeconds: 5400, state: .paused),
        ]))
    }

    @Test func aFinishedTimerIsListedAsFinished() async throws {
        timers.playsSound = false
        _ = commands.handle("timer:0.05:Tea")
        try await Task.sleep(for: .milliseconds(300))
        #expect(commands.handle("timers") == .timers([.init(id: "timer.1", label: "Tea", remainingSeconds: 0, state: .finished)]))
    }

    @Test func cancelStopsTheNamedTimerOnly() throws {
        _ = commands.handle("timer:300:Tea")
        _ = commands.handle("timer:300:Eggs")
        #expect(commands.handle("cancel-timer:timer.1") == .accepted())
        #expect(controller.model.activities["timer.1"] == nil)
        #expect(controller.model.activities["timer.2"] != nil)
        #expect(refusal(commands.handle("cancel-timer:timer.1"))?.contains("no timer 'timer.1'") == true)
        // Only timers can be canceled this way.
        _ = try activity("start", "build", "--title", "Building")
        #expect(refusal(commands.handle("cancel-timer:ext:cli/build"))?.contains("no timer 'ext:cli/build'") == true)
        #expect(controller.model.activities["ext:cli/build"] != nil)
    }

    @Test func aTimerOverTheLimitIsRefused() {
        for n in 1...TimerSource.maximumTimers { #expect(commands.handle("timer:300:Tea \(n)") == .accepted()) }
        #expect(refusal(commands.handle("timer:300:One more"))?.contains("8 timers") == true)
        #expect(timers.count == TimerSource.maximumTimers)
    }

    /// A typo in a script's id is an error, not a second activity.
    @Test func updatingAnActivityThatIsNotThereIsRefused() throws {
        _ = try activity("start", "build", "--title", "Building")
        let answer = refusal(try activity("update", "biuld", "--title", "Linking"))
        #expect(answer?.contains("no activity 'biuld'") == true)
        #expect(controller.model.activities["ext:cli/biuld"] == nil)
    }

    @Test func updatingAnActivityReplacesIt() async throws {
        _ = try activity("start", "build", "--title", "Building")
        try await Task.sleep(for: .seconds(ExternalActivityRequest.minimumUpdateInterval))
        #expect(try activity("update", "build", "--title", "Linking") == .accepted())
        guard case .generic(let content) = controller.model.activities["ext:cli/build"]?.content else {
            Issue.record("the activity is gone")
            return
        }
        #expect(content.title == "Linking")
    }

    @Test func endingAnActivityThatIsNotThereIsRefused() throws {
        _ = try activity("start", "build", "--title", "Building", "--client", "ci")
        // The same id from another client is another activity.
        #expect(refusal(try activity("end", "build"))?.contains("no activity 'build'") == true)
        #expect(refusal(try activity("end", "build", "--client", "cd"))?.contains("from client 'cd'") == true)
        #expect(controller.model.activities["ext:ci/build"] != nil)
        #expect(try activity("end", "build", "--client", "ci") == .accepted())
        #expect(refusal(try activity("end", "build", "--client", "ci")) != nil)
    }

    /// Lilt 1.0.0's command, and scripts that post the notification themselves, update an
    /// activity into being. That keeps working.
    @Test func anUpdateFromAnOlderCommandStillShowsTheActivity() {
        #expect(external.handle(#"{"action":"upsert","alert":false,"id":"build","title":"Building"}"#) == .accepted())
        #expect(controller.model.activities["ext:cli/build"] != nil)
    }

    @Test func anUnknownSymbolIsReplacedAndTheSenderWarned() throws {
        guard case .accepted(let warning?) = try activity("start", "build", "--title", "Building", "--symbol", "hammer.fil") else {
            Issue.record("no warning")
            return
        }
        #expect(warning.contains("'hammer.fil'"))
        guard case .generic(let content) = controller.model.activities["ext:cli/build"]?.content else {
            Issue.record("the activity is not shown")
            return
        }
        #expect(content.symbol == ExternalActivityRequest.defaultSymbol)
        #expect(NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil) != nil)
        #expect(try activity("start", "test", "--title", "Testing", "--symbol", "hammer.fill") == .accepted())
    }

    @Test func activitiesOverTheLimitAreRefused() throws {
        for n in 1...ExternalActivityReceiver.maximumLive {
            #expect(try activity("start", "a\(n)", "--title", "One") == .accepted())
        }
        #expect(refusal(try activity("start", "last", "--title", "One"))?.contains("16 activities") == true)
        #expect(try activity("end", "a1") == .accepted())
        #expect(try activity("start", "last", "--title", "One") == .accepted())
    }

    @Test func anUpdateRightAfterAnotherIsRefused() throws {
        _ = try activity("start", "build", "--title", "Building")
        #expect(refusal(try activity("update", "build", "--title", "Linking"))?.contains("less than 0.05 s ago") == true)
    }

    @Test func aFloodIsRefused() throws {
        let answers = try (0..<200).map { try activity("start", "a\($0 % 8)", "--title", "One \($0)") }
        #expect(answers.contains { refusal($0)?.contains("too many requests") == true })
    }

    /// The whole way round: a request posted as the command posts it, and the reply it hears.
    @Test func aRequestWithAnIdIsAnsweredUnderThatId() async throws {
        let request = UUID().uuidString
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let reply = Task { @MainActor in
            for await note in DistributedNotificationCenter.default().notifications(named: Notification.Name(CommandReply.notificationName)) {
                if note.object as? String == request { return CommandReply.outcome(in: note.userInfo) }
            }
            return nil
        }
        try await Task.sleep(for: .milliseconds(50))
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(CommandReceiver.notificationName), object: "timer:300:Tea",
            userInfo: [CommandAddress.key: pid, CommandReply.requestKey: request], deliverImmediately: true)
        #expect(await reply.value == .accepted())
        #expect(timers.count == 1)
    }
}
