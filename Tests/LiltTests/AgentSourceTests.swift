import Darwin
import Foundation
import LiltCore
import Testing
@testable import Lilt

/// The island at one end of a real socket, and `lilt hook` at the other.
@MainActor
@Suite("Agents over the socket", .serialized)
struct AgentSourceTests {
    @MainActor
    private final class Rig {
        let path = "/tmp/lilt-t-\(UUID().uuidString.prefix(8)).sock"
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let host: ActivityHost
        let source: AgentSource
        var jumps: [AgentPlace] = []
        var now: TimeInterval = 100

        init() {
            host = ActivityHost(controller: controller)
            source = AgentSource(socketPath: path)
            host.uptime = { [unowned self] in now }
            source.frontApp = { nil }
            source.onJump = { [weak self] place, _ in self?.jumps.append(place) }
            source.start(host)
        }

        func close() { source.stop() }

        var board: AgentBoard? {
            if case .agents(let board) = controller.model.activities[AgentLedger.activityID]?.content { board } else { nil }
        }

        /// Sends one hook as the command-line tool does, and returns the open connection.
        func hook(_ payload: [String: Any], place: [String: String] = [:], process: Int32? = nil) throws -> Int32 {
            let data = try JSONSerialization.data(withJSONObject: payload)
            let message = try #require(AgentHookProtocol.message(agent: .claude, payload: data, folder: "/tmp/demo", place: place, process: process))
            return try send(message)
        }

        func send(_ message: Data) throws -> Int32 {
            let descriptor = try #require(LocalSocket.connect(path))
            #expect(LocalSocket.write(message, to: descriptor))
            return descriptor
        }

        func act(_ action: AgentAction, after delay: TimeInterval = 5) {
            now += delay
            source.perform(action.id, on: AgentLedger.activityID)
        }
    }

    /// What Lilt answers, or nil if it still keeps the connection open after two seconds.
    private func answer(_ descriptor: Int32) async -> Data? {
        defer { close(descriptor) }
        return await Task.detached {
            var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            return poll(&ready, 1, 2000) > 0 ? LocalSocket.readToEnd(descriptor) : nil
        }.value
    }

    private static let asks: [String: Any] = ["session_id": "s", "hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "swift test"]]

    @Test func theAnswerGivenOnTheIslandReachesTheAgent() async throws {
        let rig = Rig()
        defer { rig.close() }
        let waiting = try rig.hook(Self.asks)
        #expect(await until(looks: 200) { rig.board?.front.request != nil })
        #expect(rig.controller.model.activities[AgentLedger.activityID]?.holdsPeek == true)
        rig.act(.allow(try #require(rig.board?.front.request?.id)))
        let reply = try #require(await answer(waiting))
        #expect(AgentHookProtocol.decode(reply) == .allow)
        #expect(rig.board?.front.request == nil)
    }

    @Test func aShortenedPeekDoesNotCountTowardTheTimeToReadTheButtons() async throws {
        let rig = Rig()
        defer { rig.close() }
        let command = String(repeating: "echo one\n", count: 10)
        let waiting = try rig.hook(Self.asks.merging(["tool_input": ["command": command]]) { $1 })
        defer { close(waiting) }
        #expect(await until(looks: 200) { rig.controller.model.peek == AgentLedger.activityID })
        let request = try #require(rig.board?.front.request?.id)
        rig.now += 2
        rig.controller.onAction = { [unowned rig] id, action in rig.source.perform(action, on: id) }
        rig.controller.send(.shortcut)
        rig.controller.send(.selectPage(.activity(AgentLedger.activityID)))
        rig.controller.send(.pressAction(index: 0))
        #expect(rig.board?.front.request?.id == request)
        rig.now += 0.5
        rig.controller.send(.pressAction(index: 0))
        #expect(rig.board?.front.request == nil)
    }

    /// The next request's Allow button is where the pressed one was.
    @Test func theSecondHalfOfADoubleClickDoesNotAllowTheNextCommand() async throws {
        let rig = Rig()
        defer { rig.close() }
        let first = try rig.hook(Self.asks), second = try rig.hook(Self.asks.merging(["tool_input": ["command": "git push"]]) { $1 })
        #expect(await until(looks: 200) { rig.board?.front.requests.count == 2 })
        rig.act(.allow(try #require(rig.board?.front.request?.id)))
        let next = try #require(rig.board?.front.request?.id)
        rig.act(.allow(next), after: 0.2)
        #expect(rig.board?.front.request?.id == next)
        rig.act(.allow(next), after: 0.4)
        #expect(rig.board?.front.request == nil)
        for waiting in [first, second] { #expect(AgentHookProtocol.decode(try #require(await answer(waiting))) == .allow) }
    }

    /// The agent in view can be another than the one that has waited longest.
    @Test func aPressMeantForTheAgentBeforeDoesNotAnswerTheOneThatCameIntoView() async throws {
        let rig = Rig()
        defer { rig.close() }
        let first = try rig.hook(Self.asks)
        defer { close(first) }
        #expect(await until(looks: 200) { rig.board?.waiting == 1 })
        let second = try rig.hook(Self.asks.merging(["session_id": "t", "tool_input": ["command": "git push"]]) { $1 })
        #expect(await until(looks: 200) { rig.board?.waiting == 2 })
        let other = AgentSessionKey(agent: .claude, id: "t")
        rig.controller.send(.command(.expand))
        rig.now += 5
        rig.controller.send(.showAgent(other, drawn: 0))
        let request = try #require(rig.board?.sessions.first { $0.key == other }?.request?.id)
        rig.act(.allow(request), after: 0.2)
        #expect(rig.board?.waiting == 2)
        rig.act(.allow(request), after: 0.4)
        #expect(rig.board?.waiting == 1)
        #expect(AgentHookProtocol.decode(try #require(await answer(second))) == .allow)
    }

    @Test func anAgentThatStopsWaitingTakesItsRequestAway() async throws {
        let rig = Rig()
        defer { rig.close() }
        let waiting = try rig.hook(Self.asks)
        #expect(await until(looks: 200) { rig.controller.model.activities[AgentLedger.activityID]?.holdsPeek == true })
        close(waiting)
        #expect(await until(looks: 200) { rig.controller.model.activities[AgentLedger.activityID]?.holdsPeek == false })
    }

    /// Claude ignores a hook that allows such a tool, and takes one that denies it.
    private static let marked: [String: Any] = ["session_id": "s", "hook_event_name": "PermissionRequest", "tool_name": "mcp__computer-use__request_access",
                                                "tool_input": ["apps": ["Notes"]], "mcp_server": ["name": "computer-use", "source": "sdk"], "permission_suggestions": [Any]()]
    private static let claude = ["bundle_id": "com.anthropic.claudefordesktop"]

    @Test func aToolThatOnlyClaudesOwnWindowCanAllowIsDeniedHere() async throws {
        let rig = Rig()
        defer { rig.close() }
        let waiting = try rig.hook(Self.marked, place: Self.claude)
        #expect(await until(looks: 200) { rig.board?.front.request != nil })
        #expect(rig.board?.actions.map(\.title) == ["Answer in Claude", "Deny"])
        rig.act(.deny(try #require(rig.board?.front.request?.id)))
        #expect(AgentHookProtocol.decode(try #require(await answer(waiting))) == .deny)
        #expect(rig.jumps.isEmpty)
    }

    /// The hook ends without an answer, and Claude's own prompt stays.
    @Test func aToolThatOnlyClaudesOwnWindowCanAllowIsAllowedThere() async throws {
        let rig = Rig()
        defer { rig.close() }
        let waiting = try rig.hook(Self.marked, place: Self.claude)
        #expect(await until(looks: 200) { rig.board?.front.request != nil })
        rig.act(.jump(try #require(rig.board?.focus)))
        #expect(await answer(waiting) == Data())
        #expect(rig.jumps.map(\.bundleID) == ["com.anthropic.claudefordesktop"])
        #expect(rig.board?.front.phase == .calling)
    }

    /// Where Allow was, the way to Claude's window comes up next.
    @Test func theSecondHalfOfADoubleClickDoesNotLeaveForTheWindow() async throws {
        let rig = Rig()
        defer { rig.close() }
        let first = try rig.hook(Self.asks), second = try rig.hook(Self.marked, place: Self.claude)
        defer { close(second) }
        #expect(await until(looks: 200) { rig.board?.front.requests.count == 2 })
        let board = try #require(rig.board)
        rig.act(.allow(try #require(board.front.request?.id)))
        #expect(AgentHookProtocol.decode(try #require(await answer(first))) == .allow)
        rig.act(.jump(board.focus), after: 0.2)
        #expect(rig.jumps.isEmpty)
        #expect(rig.board?.front.requests.count == 1)
        rig.act(.jump(board.focus), after: 0.4)
        #expect(rig.jumps.count == 1)
    }

    /// The agent runs on: only a request makes it wait.
    @Test func aReportIsLetGoAtOnce() async throws {
        let rig = Rig()
        defer { rig.close() }
        #expect(try await answer(rig.hook(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "Hello"])) == Data())
    }

    // MARK: - Words for an agent

    /// Runs `lilt hook` the way an agent does, and returns what the agent reads.
    private func lilt(_ rig: Rig, _ payload: [String: Any], _ options: [String] = []) async throws -> (status: Int32, output: String, error: String) {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lilt-hook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("in"), output = folder.appendingPathComponent("out"), error = folder.appendingPathComponent("err")
        try JSONSerialization.data(withJSONObject: payload).write(to: input)
        for file in [output, error] { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let process = Process()
        process.executableURL = Bundle(for: BundleLocator.self).bundleURL.deletingLastPathComponent().appendingPathComponent("LiltCLI")
        process.arguments = ["hook", "--agent", "claude", "--socket", rig.path] + options
        process.standardInput = try FileHandle(forReadingFrom: input)
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = try FileHandle(forWritingTo: error)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in done.resume() }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        return (process.terminationStatus, try String(contentsOf: output, encoding: .utf8), try String(contentsOf: error, encoding: .utf8))
    }

    private final class BundleLocator {}
    private static let key = AgentSessionKey(agent: .claude, id: "s")
    private static let step: [String: Any] = ["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": ["command": "ls"], "tool_response": ["stdout": "a"]]

    @Test func aNoteGoesWithTheNextStepAndWithNoOther() async throws {
        let rig = Rig()
        defer { rig.close() }
        // Without a note the agent goes on at once, and reads nothing.
        #expect(try await lilt(rig, Self.step) == (0, "", ""))
        #expect(await until(looks: 200) { rig.board?.front.reach == .nextStep })
        rig.source.say(AgentRemark("Use pnpm"), to: Self.key, answering: nil)
        let read = try await lilt(rig, Self.step)
        let object = try #require(JSONSerialization.jsonObject(with: Data(read.output.utf8)) as? [String: [String: String]])
        #expect(read.status == 0 && object["hookSpecificOutput"]?["additionalContext"]?.hasSuffix("\nUse pnpm") == true)
        #expect(await until(looks: 200) { rig.board?.front.remarks.isEmpty == true })
        #expect(try await lilt(rig, Self.step) == (0, "", ""))
    }

    /// Claude starts this hook at the end of its turn and does not wait for it. When it ends with 2, Claude wakes up.
    @Test func wordsWakeClaudeAfterItsTurn() async throws {
        let rig = Rig()
        defer { rig.close() }
        let stop: [String: Any] = ["session_id": "s", "hook_event_name": "Stop", "last_assistant_message": "Done", "background_tasks": [Any]()]
        #expect(try await lilt(rig, stop) == (0, "", ""))
        async let listening = lilt(rig, stop, ["--listen"])
        #expect(await until(looks: 400) { rig.board?.front.reach == .wake })
        rig.source.say(AgentRemark("Now the tests"), to: Self.key, answering: nil)
        let woken = try await listening
        #expect(woken.status == 2 && woken.output.isEmpty && woken.error.hasSuffix("\nNow the tests\n"))
        #expect(rig.board?.front.phase == .thinking)
    }

    @Test func theListeningHookEndsWithNothingToSay() async throws {
        let rig = Rig()
        // A Claude that would wait for it is let go at once.
        #expect(try await lilt(rig, ["session_id": "s", "hook_event_name": "Stop"], ["--listen"]) == (0, "", ""))
        let stop: [String: Any] = ["session_id": "s", "hook_event_name": "Stop", "background_tasks": [Any]()]
        async let first = lilt(rig, stop, ["--listen"])
        #expect(await until(looks: 400) { rig.board?.front.reach == .wake })
        close(try rig.hook(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "In the terminal"]))
        #expect(try await first == (0, "", ""))
        async let second = lilt(rig, stop, ["--listen"])
        #expect(await until(looks: 400) { rig.board != nil })
        try await Task.sleep(for: .milliseconds(300))
        rig.close()
        #expect(try await second == (0, "", ""))
        #expect(try await lilt(rig, stop, ["--listen"]) == (0, "", ""))
    }

    /// The buttons of a request that came while the user typed are where the send button was.
    @Test func sendingIsNotThePressOnAButtonThatCameMeanwhile() async throws {
        let rig = Rig()
        defer { rig.close() }
        close(try rig.hook(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "Go"]))
        #expect(await until(looks: 200) { rig.board != nil })
        rig.controller.send(.command(.expand))
        rig.controller.send(.selectPage(.activity(AgentLedger.activityID)))
        let desk = rig.controller.state.agentDesk
        desk.type("Later, please", to: try #require(rig.board?.front))
        let waiting = try rig.hook(Self.asks)
        #expect(await until(looks: 200) { rig.board?.front.request != nil })
        let request = try #require(rig.board?.front.request?.id)
        rig.now += 60
        let note = try #require(desk.take(for: Self.key))
        rig.source.say(note.remark, to: Self.key, answering: note.answering)
        rig.act(.allow(request), after: 0.2)
        #expect(rig.board?.front.request?.id == request && rig.board?.front.remarks.count == 1)
        rig.source.say(AgentRemark("Use make"), to: Self.key, answering: request)
        #expect(AgentHookProtocol.decode(try #require(await answer(waiting))) == .say("Use make"))
    }

    @Test(arguments: ["not json", "{}", #"{"agent":"claude","payload":{"hook_event_name":"PermissionRequest"}"#, "[1,2]"])
    func aMessageLiltCannotReadIsLetGoAtOnce(message: String) async throws {
        let rig = Rig()
        defer { rig.close() }
        #expect(try await answer(rig.send(Data((message + "\n").utf8))) == Data())
        #expect(rig.board == nil)
    }

    // MARK: - The tune of a turn

    /// A turn of one call, over and ready to be heard.
    private func finishTurn(_ rig: Rig) async throws -> AgentSessionKey {
        let call: [String: Any] = ["session_id": "s", "tool_name": "Bash", "tool_use_id": "1", "tool_input": ["command": "ls"]]
        for hook in [["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "Hello"], call.merging(["hook_event_name": "PreToolUse"]) { $1 },
                     call.merging(["hook_event_name": "PostToolUse"]) { $1 }, ["session_id": "s", "hook_event_name": "Stop"]] {
            _ = try await answer(rig.hook(hook))
        }
        #expect(await until(looks: 200) { rig.board?.tuneAction != nil })
        return try #require(rig.board?.focus)
    }

    @Test func eachScheduledNoteLightsUpOnBothIslands() throws {
        let run = AgentRun(Array(repeating: AgentRun.Beat(.run, weight: 0.5, time: 1), count: 2))
        let tune = try #require(AgentTune(run, ending: .done))
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let playback = AgentPlayback(id: 1, agent: AgentSessionKey(agent: .claude, id: "s"), tune: tune, startedAt: start)
        let second = start + tune.bars[1].start
        #expect(playback.changes.contains(second))
        #expect(playback.score(at: second - 0.001).count == 1)
        #expect(playback.score(at: second).count == 2 && playback.heard(at: second).beat == 2)
        #expect(playback.time(at: second) >= tune.bars[1].start)
        #expect(playback.heard(at: start + tune.home).mood == nil)
    }

    @Test func anUnknownOrPlayingPlayerKeepsTheChime() async throws {
        let playing = NowPlayingContent(title: "Spring", artist: "A", isPlaying: true, elapsedAnchor: .distantPast)
        for report in [NowPlayingSession.Report.unknown, .restarting, .track(playing)] {
            let rig = Rig()
            defer { rig.close() }
            var cues: [SoundCue] = []
            rig.source.onSound = { cues.append($0) }
            rig.source.tuneRules = AgentTuneRules(playsWhenDone: true)
            rig.source.musicChanged(report)
            _ = try await finishTurn(rig)
            #expect(rig.board?.playback == nil && cues == [.agentDone])
        }
    }

    @Test func musicStartingDuringAnEndingStopsOnlyTheAutomaticTune() async throws {
        let rig = Rig()
        defer { rig.close() }
        var bridge = Bridge()
        let media = NowPlayingSource(artwork: ArtworkProvider(), helper: URL(fileURLWithPath: rig.path))
        media.onReport = rig.source.musicChanged
        media.start(rig.host)
        defer { media.stop() }
        media.receive(bridge.empty(), at: Date())
        rig.source.tuneRules = AgentTuneRules(playsWhenDone: true)
        let agent = try await finishTurn(rig)
        let ending = try #require(rig.board?.playback)
        #expect(!ending.isAsked)
        media.receive(bridge.state(.springConstant, playing: true, elapsed: 0, at: Date()), at: Date())
        rig.source.tunes.onStart(ending.id, Date())
        #expect(rig.board?.playback == nil)
        rig.act(.play(agent))
        media.receive(bridge.state(.interruptible, playing: true, elapsed: 0, at: Date()), at: Date())
        #expect(rig.board?.playback?.isAsked == true)
    }

    @Test func aRequestStopsTheTuneAndTheMusicGoesOn() async throws {
        let rig = Rig()
        defer { rig.close() }
        var commands: [MediaCommand] = []
        rig.source.music.send = { commands.append($0) }
        var track = NowPlayingContent(title: "Spring", artist: "A", isPlaying: true, elapsedAnchor: .distantPast)
        rig.source.musicChanged(.track(track))
        let agent = try await finishTurn(rig)
        #expect(commands.isEmpty && rig.board?.playback == nil, "Nothing plays by itself.")
        rig.act(.play(agent))
        #expect(rig.board?.playback != nil && commands == [.pause])
        track.isPlaying = false
        rig.source.musicChanged(.track(track))
        let waiting = try rig.hook(Self.asks)
        defer { close(waiting) }
        #expect(await until(looks: 200) { rig.board?.front.request != nil })
        #expect(rig.board?.playback == nil)
        #expect(await until { commands == [.pause, .play] })
    }

    @Test func aStoppedTuneStaysStopped() async throws {
        let rig = Rig()
        defer { rig.close() }
        let agent = try await finishTurn(rig)
        rig.act(.play(agent))
        rig.act(.hush(agent))
        rig.act(.play(agent))
        let second = try #require(rig.board?.playback?.id)
        // The first one's sound was still being made. Its start and end mean nothing to the second.
        rig.source.tunes.onStart(second - 1, .distantPast)
        rig.source.tunes.onEnd(second - 1)
        #expect(rig.board?.playback?.id == second && rig.board?.playback?.startedAt != .distantPast)
        rig.act(.hush(agent))
        #expect(rig.board?.playback == nil && rig.board?.tuneAction?.symbol == "play.fill")
    }

    @Test func withTheIslandsSoundsOffThereIsNoTune() async throws {
        let rig = Rig()
        defer { rig.close() }
        let agent = try await finishTurn(rig)
        rig.source.tuneRules = AgentTuneRules(isOn: false)
        #expect(rig.board?.tuneAction == nil)
        rig.act(.play(agent))
        #expect(rig.board?.playback == nil)
    }

    // MARK: - The end

    @Test func quittingLetsEveryAgentGoOn() async throws {
        let rig = Rig()
        let waiting = try rig.hook(Self.asks)
        #expect(await until(looks: 200) { rig.board != nil })
        rig.close()
        #expect(await answer(waiting) == Data())
        #expect(!FileManager.default.fileExists(atPath: rig.path))
    }

    @Test func aSessionGoesWhenItsProcessEnds() async throws {
        let rig = Rig()
        defer { rig.close() }
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["30"]
        try agent.run()
        defer { if agent.isRunning { agent.terminate() } }
        close(try rig.hook(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "Hello"], process: agent.processIdentifier))
        #expect(await until(looks: 200) { rig.board != nil })
        agent.terminate()
        #expect(await until(looks: 200) { rig.board == nil })
    }

    /// Lilt can hang. The agent then goes on after two seconds.
    @Test func aLiltThatDoesNotReadHoldsNoAgent() async throws {
        let path = "/tmp/lilt-t-\(UUID().uuidString.prefix(8)).sock"
        let listener = try #require(LocalSocket.listen(path))
        defer { close(listener); unlink(path) }
        let descriptor = try #require(LocalSocket.connect(path))
        let start = ContinuousClock.now
        let written = await withCheckedContinuation { continuation in
            var isOver = false
            let queue = DispatchQueue(label: "write")
            DispatchQueue.global().async {
                let result = LocalSocket.write(Data(count: 2_000_000), to: descriptor)
                queue.async { if !isOver { isOver = true; continuation.resume(returning: result as Bool?) } }
            }
            queue.asyncAfter(deadline: .now() + 6) {
                guard !isOver else { return }
                isOver = true
                shutdown(descriptor, SHUT_RDWR)
                continuation.resume(returning: nil)
            }
        }
        close(descriptor)
        #expect(written == false)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func theServerCanGoWhileItAnswers() {
        for _ in 0..<200 {
            let server = AgentHookServer(path: "/tmp/lilt-t-\(UUID().uuidString.prefix(8)).sock")
            server.start()
            server.reply("nobody", Data())
        }
    }

    @Test func openGoesToThePlaceTheSessionRunsIn() async throws {
        let rig = Rig()
        defer { rig.close() }
        close(try rig.hook(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "Hello"], place: ["bundle_id": "com.apple.Terminal", "tty": "/dev/ttys004"]))
        #expect(await until(looks: 200) { rig.board != nil })
        rig.act(.jump(try #require(rig.board).focus))
        #expect(rig.jumps.map(\.bundleID) == ["com.apple.Terminal"])
    }
}
