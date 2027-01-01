import AppKit
import LiltCore

/// Feeds what coding agents report into the island, and the user's answers back.
@MainActor
final class AgentSource: ActivitySource, ActionHandling {
    static let source = AgentLedger.source

    private var ledger = AgentLedger()
    private let server: AgentHookServer
    private weak var host: ActivityHost?
    private var sweep: DispatchSourceTimer?
    private var watches: [Int32: ProcessWatch] = [:]

    var onSound: ((SoundCue) -> Void)?
    var onCompanionEvent: ((CompanionEvent) -> Void)?
    var onJump: (AgentPlace, String?) -> Void = AppJump.go
    let tunes = TunePlayer()
    /// The user's own music, which waits while a tune plays.
    let music = MusicPause()
    var tuneRules = AgentTuneRules() { didSet { if tuneRules != oldValue { send(.tuneRules(tuneRules)) } } }
    /// The app the user looks at.
    var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    init(socketPath: String = AgentHookInstaller.socketPath()) { server = AgentHookServer(path: socketPath) }

    /// Whether agents can reach Lilt.
    var isListening: Bool { server.isListening }

    func start(_ host: ActivityHost) {
        self.host = host
        server.onEvent = { [weak self] event, request in MainActor.assumeIsolated { self?.take(event, request: request) } }
        server.onReply = { [weak self] event in self?.send(event) }
        server.start()
        tunes.onStart = { [weak self] id, date in self?.send(.tuneStarted(id, at: date)) }
        tunes.onEnd = { [weak self] id in self?.send(.tuneEnded(id)) }
    }

    func stop() {
        send(.releaseAll)
        sweep?.cancel()
        sweep = nil
        watches = [:]
        server.stop()
        host = nil
    }

    func perform(_ actionID: String, on activityID: ActivityID) {
        guard let host, let board = ledger.board else { return }
        // The agent in view can be another than the board's front.
        let answersRequest = board.sessions.contains { $0.request != nil && board.showing($0.key).actions.contains { $0.id == actionID } }
        guard !answersRequest || host.canAnswer(activityID) else { return }
        send(.action(actionID))
    }

    /// What the user typed for an agent.
    func say(_ remark: AgentRemark, to key: AgentSessionKey, answering request: String?) {
        send(.say(key, remark, answering: request))
    }

    func unsay(_ key: AgentSessionKey) { send(.unsay(key)) }

    /// Puts the session in front away, and leaves what it asked to its own window.
    func dismiss(_ activityID: ActivityID) {
        if let board = ledger.board { send(.action(AgentAction.dismiss(board.focus).id)) }
    }

    /// An ending that began by itself makes way for music. One the user asked for plays on.
    func musicChanged(_ report: NowPlayingSession.Report) {
        music.report = report
        if let playback = ledger.playback, !playback.isAsked, case .track(let track) = report, track.isPlaying {
            send(.action(AgentAction.hush(playback.agent).id))
        }
    }

    /// The end of a turn has its chime, and no tune, while the user's music plays or may be playing.
    private func take(_ event: AgentHookEvent, request: String?) {
        // Read before the server stopped, and handed over after.
        guard host != nil else { return }
        if case .finished = event.kind, tuneRules.playsWhenDone { send(.tuneRules(AgentTuneRules(isOn: tuneRules.isOn, playsWhenDone: music.report.isQuiet))) }
        send(.hook(event, requestID: request, isInFront: isInFront(event)))
        switch event.kind {
        case .started, .prompt, .finished: readBranch(event)
        default: break
        }
        switch event.kind {
        case .toolEnded, .finished: if event.key.agent == .codex { readCodexFile(event) }
        default: break
        }
    }

    /// Two sessions in one app may be in two tabs, and only one of them is on screen.
    private func isInFront(_ event: AgentHookEvent) -> Bool {
        guard let app = (event.place ?? ledger.sessions.first { $0.key == event.key }?.place)?.bundleID, app == frontApp() else { return false }
        return !ledger.sessions.contains { $0.key != event.key && $0.place?.bundleID == app }
    }

    private func readBranch(_ event: AgentHookEvent) {
        guard let folder = event.folder else { return }
        Task.detached(priority: .utility) { [weak self] in
            let branch = GitFolder.branch(of: folder)
            await self?.send(.branch(event.key, branch))
        }
    }

    /// Codex writes its limits, and how full its memory is, only to its session file.
    private func readCodexFile(_ event: AgentHookEvent) {
        guard let path = event.transcript else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let file = FileHandle(forReadingAtPath: path), let size = try? file.seekToEnd() else { return }
            try? file.seek(toOffset: size > 131_072 ? size - 131_072 : 0)
            guard let tail = try? file.readToEnd() else { return }
            let read = AgentLimits.codexTail(tail, now: Date())
            if let limits = read.limits { await self?.send(.limits(limits)) }
            if let context = read.context { await self?.send(.context(event.key, context)) }
        }
    }

    private func send(_ event: AgentLedgerEvent) {
        let wasPlaying = ledger.playback != nil
        defer { if (ledger.playback != nil) != wasPlaying { music.listen(!wasPlaying) } }
        for effect in ledger.reduce(event, now: Date()) {
            switch effect {
            case .publish(let activity, let alert): host?.upsert(activity, alert: alert)
            case .end: host?.end(AgentLedger.activityID)
            case .reply(let request, let answer): server.reply(request, AgentHookProtocol.encode(answer))
            case .hold(let sessions): server.hold(sessions)
            case .jump(let place, let folder): onJump(place, folder)
            case .sound(let cue): onSound?(cue)
            case .companion(let event): onCompanionEvent?(event)
            case .watch(let process): watch(process)
            case .sweep(let delay): wake(after: delay)
            case .play(let playback): tunes.play(playback)
            case .hush: tunes.stop()
            }
        }
    }

    private func watch(_ process: Int32) {
        watches[process] = ProcessWatch(process) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.watches[process] = nil
                self?.send(.processEnded(process))
            }
        }
        // It ended before it could be watched.
        if watches[process] == nil { DispatchQueue.main.async { [weak self] in self?.send(.processEnded(process)) } }
    }

    private func wake(after delay: TimeInterval?) {
        sweep?.cancel()
        sweep = nil
        guard let delay else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(Int(min(delay * 100, 5000))))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.send(.sweep) } }
        sweep = timer
        timer.resume()
    }
}
