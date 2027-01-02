import AppKit
import Testing
@testable import Lilt
import LiltCore

/// What Lilt answers to requests from the `lilt` command, and what the island shows after them.
/// One at a time: every receiver alive in this process hears a request posted to it.
@Suite("Answers to the lilt command", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct CommandAnswerTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let timers = TimerSource(defaults: MemoryDefaults())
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

    private func warning(_ outcome: CommandReply.Outcome) -> String? {
        if case .accepted(let warning) = outcome { warning } else { nil }
    }

    /// How many timers `lilt timer list` would show.
    private var timerCount: Int {
        if case .timers(let timers) = commands.handle("timers") { timers.count } else { 0 }
    }

    private func refusal(_ outcome: CommandReply.Outcome) -> String? {
        if case .refused(let reason) = outcome { reason } else { nil }
    }

    @Test func aRequestThatWorkedIsAccepted() throws {
        #expect(commands.handle("expand") == .accepted())
        #expect(controller.model.isExpanded)
        #expect(commands.handle("timer:300:Tea") == .accepted())
        #expect(timerCount == 1)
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
        #expect(commands.handle("timers") == .timers([]))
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
        // The island still offers it back for a moment; the command is done with it.
        #expect(commands.handle("timers") == .timers([.init(id: "timer.2", label: "Eggs", remainingSeconds: 300, state: .running)]))
        #expect(refusal(commands.handle("cancel-timer:timer.1"))?.contains("no timer 'timer.1'") == true)
        // Only timers can be canceled this way.
        _ = try activity("start", "build", "--title", "Building")
        #expect(refusal(commands.handle("cancel-timer:ext:cli/build"))?.contains("no timer 'ext:cli/build'") == true)
        #expect(controller.model.activities["ext:cli/build"] != nil)
    }

    /// `lilt timer list` still shows a timer for a moment after it finished.
    @Test func aFinishedTimerCanBeCancelledToo() async throws {
        _ = commands.handle("timer:1:Egg")
        let id = try #require(controller.model.activities.ranked.first?.id)
        while case .timer(let timer)? = controller.model.activities[id]?.content, !timer.isFinished {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(timerCount == 1)
        #expect(commands.handle("cancel-timer:\(id.rawValue)") == .accepted())
        #expect(timerCount == 0)
        #expect(refusal(commands.handle("cancel-timer:\(id.rawValue)")) != nil)
    }

    @Test func aTimerOverTheLimitIsRefused() {
        for n in 1...TimerLedger.maximumTimers { #expect(commands.handle("timer:300:Tea \(n)") == .accepted()) }
        #expect(refusal(commands.handle("timer:300:One more"))?.contains("8 timers") == true)
        #expect(timerCount == TimerLedger.maximumTimers)
    }

    /// As in Lilt 1.0.0, whose scripts may never use `start`. The warning shows a typo in the id.
    @Test func updatingAnActivityThatIsNotThereStartsItWithAWarning() throws {
        _ = try activity("start", "build", "--title", "Building")
        let answer = try activity("update", "biuld", "--title", "Linking")
        #expect(warning(answer)?.contains("no activity 'biuld'") == true)
        #expect(controller.model.activities["ext:cli/biuld"] != nil)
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

    /// The island is as the script wants it, so its cleanup must not fail.
    @Test func endingAnActivityThatIsNotThereOnlyWarns() throws {
        _ = try activity("start", "build", "--title", "Building", "--client", "ci")
        // The same id from another client is another activity.
        #expect(warning(try activity("end", "build"))?.contains("no activity 'build'") == true)
        #expect(warning(try activity("end", "build", "--client", "cd"))?.contains("from client 'cd'") == true)
        #expect(controller.model.activities["ext:ci/build"] != nil)
        #expect(try activity("end", "build", "--client", "ci") == .accepted())
        #expect(warning(try activity("end", "build", "--client", "ci")) != nil)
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

    /// The whole way round: posts a request as the command posts it and returns the reply it hears.
    /// Without a reply it returns nil at the suite's time limit.
    private func ask(_ name: String, _ object: String) async -> CommandReply.Outcome? {
        let request = UUID().uuidString
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let center = DistributedNotificationCenter.default()
        let (replies, reply) = AsyncStream.makeStream(of: CommandReply.Outcome?.self)
        let observer = center.addObserver(forName: Notification.Name(CommandReply.notificationName), object: request, queue: .main) {
            reply.yield(CommandReply.outcome(in: $0.userInfo))
        }
        defer { center.removeObserver(observer) }
        center.postNotificationName(
            Notification.Name(name), object: object,
            userInfo: [CommandAddress.key: pid, CommandReply.requestKey: request], deliverImmediately: true)
        return await replies.first { _ in true } ?? nil
    }

    @Test func aRequestWithAnIdIsAnsweredUnderThatId() async {
        #expect(await ask(LiltCommand.notificationName, "timer:300:Tea") == .accepted())
        #expect(timerCount == 1)
    }

    /// Two calls in the same moment each get the state of their moment, and the file that the
    /// drive scripts read is still written.
    @Test func theStateIsAnsweredEachTimeItIsAskedFor() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("debug-state.json")
        _ = NSApplication.shared
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        let debug = DebugInterface(controller: controller, window: window, stateURL: file)
        for expanded in [false, true] {
            controller.send(.command(expanded ? .expand : .collapse))
            guard case .state(let text) = await ask(LiltCommand.debugNotificationName, "state") else {
                Issue.record("no state")
                return
            }
            let state = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(state["expanded"] as? Bool == expanded)
            #expect(state["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier))
            #expect(try String(contentsOf: file, encoding: .utf8) == text)
        }
        withExtendedLifetime(debug) {}
    }

    /// A `lilt://` address does what the same words of the `lilt` command do, and a part that is off refuses it too.
    @Test func anAddressDoesWhatTheCommandDoes() throws {
        let before = timerCount
        #expect(commands.open(try #require(URL(string: "lilt://timer/3m/Tea"))) == .accepted())
        #expect(timerCount == before + 1)
        if case .refused = commands.open(try #require(URL(string: "lilt://activity/start/build"))) {} else {
            Issue.record("An address started a live activity.")
        }
        commands.isOn = { $0 != .timers }
        let refused = commands.open(try #require(URL(string: "lilt://timer/3m")))
        // With the timers off, the list of timers is refused too, so they are counted once they are on again.
        commands.isOn = { _ in true }
        if case .refused(let reason) = refused {
            #expect(reason.contains("off"))
        } else {
            Issue.record("A timer started with the timers off.")
        }
        #expect(timerCount == before + 1)
    }
}
