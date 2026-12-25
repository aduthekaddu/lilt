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

    @Test func aTimerOverTheLimitIsRefused() {
        for n in 1...TimerSource.maximumTimers { #expect(commands.handle("timer:300:Tea \(n)") == .accepted()) }
        #expect(refusal(commands.handle("timer:300:One more"))?.contains("8 timers") == true)
        #expect(timers.count == TimerSource.maximumTimers)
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
