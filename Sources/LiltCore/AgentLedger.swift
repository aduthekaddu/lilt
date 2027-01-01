import Foundation

public enum AgentLedgerEvent: Equatable, Sendable {
    /// A hook reported. `requestID` names the connection that waits for an answer. `isInFront` is whether the
    /// user already looks at the agent's window.
    case hook(AgentHookEvent, requestID: String?, isInFront: Bool)
    case action(String)
    /// The user typed this for an agent. `answering` names what it asked when they began (`AgentRequest.asks`).
    case say(AgentSessionKey, AgentRemark, answering: String?)
    /// Takes back what the agent has not heard yet.
    case unsay(AgentSessionKey)
    /// The agent stopped waiting: the user answered in its window, or it is gone.
    case requestGone(String)
    /// The connection took the reply, so these words no longer need to wait.
    case delivered(String)
    case processEnded(Int32)
    case branch(AgentSessionKey, String?)
    case limits(AgentLimits)
    case context(AgentSessionKey, Double)
    case sweep
    case releaseAll
    case tuneRules(AgentTuneRules)
    /// The first note of the tune with this id sounds then, and its last one has faded.
    case tuneStarted(Int, at: Date), tuneEnded(Int)
}

public enum AgentLedgerEffect: Equatable, Sendable {
    case publish(Activity, alert: Bool)
    case end
    case reply(requestID: String, AgentAnswer)
    /// The sessions with words that wait for them. Their next hook that can carry words waits for a reply.
    case hold(Set<AgentSessionKey>)
    case jump(AgentPlace, folder: String?)
    case sound(SoundCue)
    case companion(CompanionEvent)
    /// Tell the ledger when this process ends.
    case watch(Int32)
    /// Send `.sweep` once, after this long. Replaces an earlier one.
    case sweep(after: TimeInterval?)
    case play(AgentPlayback), hush
}

/// Every coding-agent session: what each does, what each waits for, and which one is in front.
public struct AgentLedger: Equatable, Sendable {
    public static let source = "agent"
    public static let activityID: ActivityID = "agents"
    public static let maximumSessions = 12
    /// How long the closed island shows that a turn ended.
    public static let newsLifetime: TimeInterval = 25
    /// How long a finished session stays on the page.
    public static let finishedLifetime: TimeInterval = 30 * 60
    /// A busy session whose process is unknown is given up after this long without a word.
    public static let silence: TimeInterval = 15 * 60

    /// In the order they started, so nothing moves under the pointer.
    public private(set) var sessions: [AgentSession] = []
    public private(set) var limits: [AgentLimits] = []
    var focus: AgentSessionKey?
    /// The user chose the session in front.
    var isPicked = false
    private var watched: Set<Int32> = []
    /// What plays, and by which rules (AgentPlayback.swift).
    var tunes = AgentTuneRules()
    public internal(set) var playback: AgentPlayback?
    var playbacks = 0

    public init() {}

    public var board: AgentBoard? {
        guard let front = focus ?? sessions.first?.key else { return nil }
        return AgentBoard(sessions: sessions, focus: front, limits: limits, tunes: tunes, playback: playback)
    }

    public mutating func reduce(_ event: AgentLedgerEvent, now: Date) -> [AgentLedgerEffect] {
        var effects: [AgentLedgerEffect] = []
        let before = self
        var alert = false
        switch event {
        case .hook(let hook, let requestID, let isInFront):
            alert = take(hook, requestID: requestID, isInFront: isInFront, now: now, &effects)
            if alert, case .finished = hook.kind { playEnding(of: hook.key, &effects) }
        case .action(let id):
            guard let action = AgentAction(id: id, sessions: sessions) else { return [] }
            perform(action, now: now, &effects)
        case .say(let key, let remark, let answering):
            say(remark, to: key, answering: answering, now: now, &effects)
        case .unsay(let key):
            edit(key) { $0.notes.removeAll { $0.request == nil } }
        case .delivered(let id):
            for index in sessions.indices {
                sessions[index].notes.removeAll { $0.request == id }
                if sessions[index].pendingTurn?.request == id { sessions[index].pendingTurn = nil }
            }
        case .requestGone(let id):
            for index in sessions.indices {
                var session = sessions[index]
                if session.ear == id { session.ear = nil }
                for note in session.notes.indices where session.notes[note].request == id { session.notes[note].request = nil }
                if let turn = session.pendingTurn, turn.request == id {
                    session.pendingTurn = nil
                    switch turn.recovery {
                    case .restore(var before):
                        if session.state == .thinking, session.steps.isEmpty {
                            before.notes = session.notes
                            session = before
                        }
                    case .finish(let stage, let isInFront):
                        alert = finish(&session, with: stage, isInFront: isInFront, now: now, &effects)
                    }
                }
                sessions[index] = session
            }
            edit(requestID: id) { session, index in
                session.requests.remove(at: index)
                session.lastEventAt = now
            }
        case .processEnded(let process):
            watched.remove(process)
            for session in sessions where session.process == process { remove(session.key, &effects) }
        case .branch(let key, let branch):
            edit(key) { $0.branch = branch }
        case .limits(let newer):
            if let index = limits.firstIndex(where: { $0.agent == newer.agent }) { limits[index] = limits[index].merged(with: newer) }
            else { limits.append(newer) }
        case .context(let key, let share):
            edit(key) { $0.context = share }
        case .sweep:
            tidy(now: now, &effects)
        case .releaseAll:
            for session in sessions { remove(session.key, &effects) }
            watched = []
        case .tuneRules(let rules):
            tunes = rules
        case .tuneStarted(let id, let date):
            if playback?.id == id { playback?.startedAt = date }
        case .tuneEnded(let id):
            if playback?.id == id { playback = nil }
        }
        chooseFocus()
        let waiting = Set(sessions.filter { !$0.remarks.isEmpty }.map(\.key))
        if waiting != Set(before.sessions.filter { !$0.remarks.isEmpty }.map(\.key)) { effects.append(.hold(waiting)) }
        keepTune(&effects)
        guard self != before || alert else { return effects }
        if let board {
            effects.append(.publish(activity(of: board), alert: alert))
        } else if !before.sessions.isEmpty {
            effects.append(.end)
        }
        effects.append(.sweep(after: nextSweep(now: now)))
        return effects
    }

    // MARK: - Hooks

    /// Returns whether the island should show it now.
    private mutating func take(_ hook: AgentHookEvent, requestID: String?, isInFront: Bool, now: Date, _ effects: inout [AgentLedgerEffect]) -> Bool {
        // A hook that could carry words waits for a reply, also when there are none any more.
        var words: AgentAnswer = .elsewhere
        defer { if let requestID, hook.canCarryWords { effects.append(.reply(requestID: requestID, words)) } }
        if case .ended = hook.kind {
            remove(hook.key, &effects)
            return false
        }
        if index(of: hook.key) == nil {
            // A status line is drawn for sessions that never did anything too.
            if case .vitals = hook.kind { return false }
            makeRoom(&effects)
            sessions.append(AgentSession(key: hook.key, project: hook.key.agent.displayName, startedAt: now))
        }
        guard let index = index(of: hook.key) else { return false }
        var session = sessions[index]
        defer { sessions[index] = session }
        session.lastEventAt = now
        if let folder = hook.folder, folder != session.folder {
            // An agent that steps into a subfolder still works on the same project.
            if session.folder.map({ !folder.hasPrefix($0 + "/") }) ?? true {
                session.folder = folder
                session.project = Self.project(folder) ?? session.key.agent.displayName
            }
        }
        if let place = hook.place { session.place = place }
        if let model = hook.model { session.model = model }
        if let process = hook.process {
            session.process = process
            if watched.insert(process).inserted { effects.append(.watch(process)) }
        }

        func hear() -> Bool {
            guard let requestID, hook.canCarryWords, !session.remarks.isEmpty else { return false }
            let heard = session.takeRemarks(for: requestID)
            words = .say(AgentRemark.told(heard))
            return true
        }

        switch hook.kind {
        case .started, .helpers, .listens, .calling, .vitals, .ended: break
        default: if !hook.isHelper { session.pendingTurn = nil }
        }
        if case .finished = hook.kind { session.answer = hook.answer }
        switch hook.kind {
        case .started:
            // Agents also report this in the middle of a turn, when they shorten their memory or take the next step.
            if !session.phase.isBusy {
                session.state = .ready
                session.isQuiet = true
            }

        case .prompt(let words):
            release(&session, &effects)
            begin(&session, with: words, now: now, &effects)

        case .toolStarted(let call):
            resume(&session, isHelper: hook.isHelper, now: now, &effects)
            session.state = .working
            session.begin(call, isHelper: hook.isHelper)
            // What its helpers do shows in the score, and the session keeps saying what it does itself.
            if !hook.isHelper {
                session.headline = call.sentence
                session.show(call.stage)
            }
            if let change = hook.tasks { session.tasks = change.applied(to: session.tasks) }

        case .toolEnded(let call, let failed):
            resume(&session, isHelper: hook.isHelper, now: now, &effects)
            if let answered = session.allowed.firstIndex(where: { $0.isSame(as: call) }) {
                session.allowed.remove(at: answered)
            } else if let index = session.requests.firstIndex(where: { $0.isAbout(call) }) {
                // The user allowed it in the agent's own window.
                effects.append(.reply(requestID: session.requests.remove(at: index).id, .elsewhere))
            }
            session.finish(call, failed: failed, isHelper: hook.isHelper, at: now)
            if !hook.isHelper {
                session.state = .thinking
                session.headline = hear() ? "Read your note" : "Thinking…"
                session.show(call.stage)
            }
            if let diff = call.diff, !failed { session.diff.record(diff) }
            if let change = hook.tasks { session.tasks = change.applied(to: session.tasks) }

        case .helpers(let change):
            session.helpers = max(0, session.helpers + change)

        case .asked(let subject, let allow):
            guard let requestID else { return false }
            resume(&session, isHelper: hook.isHelper, now: now, &effects)
            session.requests.append(AgentRequest(id: requestID, subject: subject, allow: allow))
            effects.append(.sound(.approval))
            return true

        case .calling(let words):
            // Agents also notify about what they already asked through a request, here or in their own window.
            guard session.requests.isEmpty, !(hook.isReminder && (session.state == .finished || session.state == .calling)) else { return false }
            session.state = .calling
            session.headline = words
            session.stage = .message(words)
            // The card shows these words now, so there is no answer on it to copy.
            session.answer = nil
            session.isQuiet = false
            guard !isInFront else { return false }
            effects.append(.sound(.approval))
            return true

        case .finished(let last) where hear():
            // It goes on with them instead of stopping. The hook that listens stays until that is certain.
            if let requestID {
                session.pendingTurn = .init(request: requestID, recovery: .finish(last.map { .message($0) }, isInFront: isInFront))
            }
            release(&session, &effects)
            resume(&session, isHelper: true, now: now, &effects)
            session.isResting = false
            session.state = .thinking
            session.headline = "Read your note"

        case .listens:
            silence(&session, &effects)
            session.ear = requestID
            // The turn ended between the last key and Return.
            if session.state == .finished, !session.remarks.isEmpty { wake(&session, now: now, &effects) }

        case .finished(let words):
            return finish(&session, with: words.map { .message($0) }, isInFront: isInFront, now: now, &effects)

        case .failed(let words):
            release(&session, &effects)
            session.state = .failed
            session.turnEndedAt = now
            session.headline = "Stopped early"
            session.stage = .failure(words)
            session.settle(at: now)
            session.isQuiet = false
            effects.append(.companion(.agentFailed))
            guard !isInFront else { return false }
            effects.append(.sound(.agentError))
            return true

        case .interrupted:
            release(&session, &effects)
            session.state = .ready
            session.turnEndedAt = now
            session.headline = "Stopped"
            session.settle(at: now)
            session.helpers = 0
            // The user did it, so there is nothing to tell.
            session.isQuiet = true

        case .vitals(let context, let reported):
            if let context { session.context = context }
            if let reported {
                if let old = limits.firstIndex(where: { $0.agent == reported.agent }) { limits[old] = limits[old].merged(with: reported) }
                else { limits.append(reported) }
            }

        case .ended:
            break
        }
        return false
    }

    /// The turn is over. Whether the user should hear of it.
    private func finish(_ session: inout AgentSession, with stage: AgentStage?, isInFront: Bool, now: Date, _ effects: inout [AgentLedgerEffect]) -> Bool {
        release(&session, &effects)
        session.state = .finished
        session.isResting = true
        session.turnEndedAt = now
        session.headline = "Done in \(Self.length(session.turnLength(at: now)))"
        if let stage { session.stage = stage }
        session.settle(at: now)
        session.helpers = 0
        session.isQuiet = false
        // Words that came too late for the last hook of the turn start the next one, when the hook that listens is there already.
        guard session.ear == nil || session.remarks.isEmpty else {
            wake(&session, now: now, &effects)
            return false
        }
        effects.append(.companion(.agentFinished))
        guard !isInFront else { return false }
        effects.append(.sound(.agentDone))
        return true
    }

    /// A new turn. The last one is over, so none of it is shown as if it were this one's.
    private func begin(_ session: inout AgentSession, with words: String?, now: Date, _ effects: inout [AgentLedgerEffect]) {
        silence(&session, &effects)
        session.isResting = false
        session.state = .thinking
        session.headline = "Thinking…"
        session.stage = words.map { .prompt($0) } ?? .idle
        session.answer = nil
        session.startTurn(at: now)
        if session.tasks?.isDone == true { session.tasks = nil }
        session.helpers = 0
        session.isQuiet = false
    }

    /// Starts the next turn with all that waits to be said.
    private func wake(_ session: inout AgentSession, now: Date, _ effects: inout [AgentLedgerEffect]) {
        guard let ear = session.ear else { return }
        let remarks = session.takeRemarks(for: ear), words = remarks.map(\.words).joined(separator: "\n")
        effects.append(.reply(requestID: ear, .say(AgentRemark.told(remarks))))
        session.ear = nil
        session.pendingTurn = .init(request: ear, recovery: .restore(session))
        begin(&session, with: AgentText.prose(words), now: now, &effects)
    }

    /// Lets go of the hook that listens for words after a turn.
    private func silence(_ session: inout AgentSession, _ effects: inout [AgentLedgerEffect]) {
        if let ear = session.ear { effects.append(.reply(requestID: ear, .elsewhere)) }
        session.ear = nil
    }

    /// Work after the end of a turn: the agent went on without a new request from the user. When only a helper works on, the agent
    /// itself still rests, and can be woken.
    private func resume(_ session: inout AgentSession, isHelper: Bool, now: Date, _ effects: inout [AgentLedgerEffect]) {
        if !isHelper {
            silence(&session, &effects)
            session.isResting = false
        }
        session.isQuiet = false
        guard session.turnEndedAt != nil else { return }
        session.startTurn(at: now)
    }

    // MARK: - The user

    private mutating func perform(_ action: AgentAction, now: Date, _ effects: inout [AgentLedgerEffect]) {
        switch action {
        case .allow(let id): answer(id, .allow, now: now, &effects)
        case .always(let id): answer(id, .always, now: now, &effects)
        case .deny(let id): answer(id, .deny, now: now, &effects)

        case .pick(let asked, let option):
            guard let id = request(asking: asked) else { return }
            var isSettled = false
            edit(requestID: id) { session, index in
                guard case .questions(let questions, var picks, let position) = session.requests[index].subject,
                      questions.indices.contains(position), questions[position].options.indices.contains(option) else { return }
                if questions[position].allowsSeveral {
                    if let old = picks[position].firstIndex(of: option) { picks[position].remove(at: old) } else { picks[position] = (picks[position] + [option]).sorted() }
                } else {
                    picks[position] = [option]
                    isSettled = true
                }
                session.requests[index].subject = .questions(questions, picks: picks, position: position)
            }
            if isSettled { nextQuestion(id, now: now, &effects) }

        case .send(let asked):
            if let id = request(asking: asked) { nextQuestion(id, now: now, &effects) }

        case .jump(let key):
            guard let index = index(of: key), let place = sessions[index].place else { return }
            var session = sessions[index]
            if let request = session.request {
                // Some agents ask in their own window only once nobody else is asking.
                release(&session, &effects)
                session.state = .calling
                session.headline = "Waits for your answer"
                if case .permission(let call, _) = request.subject { session.stage = call.stage.shortened }
                sessions[index] = session
            }
            effects.append(.jump(place, folder: session.folder))

        case .focus(let key):
            focus = key
            isPicked = true

        case .dismiss(let key):
            remove(key, &effects)

        case .play(let key): playTurn(of: key, &effects)
        case .hush(let key): if playback?.agent == key { stopTune(&effects) }
        }
    }

    /// Words for an agent answer what it asks, wake it, or wait for the end of its next step.
    private mutating func say(_ remark: AgentRemark, to key: AgentSessionKey, answering: String?, now: Date, _ effects: inout [AgentLedgerEffect]) {
        guard !remark.words.isEmpty, let index = index(of: key), key.hearsWords else { return }
        // Only what they were typed for. A request that came since then is not answered by them.
        if let answering, let request = sessions[index].requests.first(where: { $0.asks == answering }) {
            guard case .questions(var questions, var picks, let position) = request.subject else {
                sessions[index].notes.append(.init(remark: remark, request: request.id))
                return answer(request.id, .say(remark.told), now: now, &effects)
            }
            questions[position].options.append(AgentQuestion.Option(remark.words))
            let own = questions[position].options.count - 1
            picks[position] = questions[position].allowsSeveral ? picks[position] + [own] : [own]
            edit(requestID: request.id) {
                $0.requests[$1].subject = .questions(questions, picks: picks, position: position)
                $0.requests[$1].own.append(AgentRemark("My answer to “\(questions[position].text)”: \(remark.words)", line: remark.line))
            }
            return nextQuestion(request.id, now: now, &effects)
        }
        sessions[index].notes.append(.init(remark: remark))
        sessions[index].lastEventAt = now
        if sessions[index].reach == .wake { wake(&sessions[index], now: now, &effects) }
    }

    /// The request whose question on screen is this one.
    private func request(asking asked: String) -> String? { sessions.lazy.flatMap(\.requests).first { $0.asks == asked }?.id }

    private mutating func nextQuestion(_ id: String, now: Date, _ effects: inout [AgentLedgerEffect]) {
        guard let request = sessions.lazy.flatMap(\.requests).first(where: { $0.id == id }),
              case .questions(let questions, let picks, let position) = request.subject, !picks[position].isEmpty else { return }
        if position + 1 < questions.count {
            edit(requestID: id) { $0.requests[$1].subject = .questions(questions, picks: picks, position: position + 1) }
        } else {
            answer(id, .answers(zip(questions, picks).map { question, picked in picked.map { question.options[$0].answer } }), now: now, &effects)
        }
    }

    private mutating func answer(_ id: String, _ answer: AgentAnswer, now: Date, _ effects: inout [AgentLedgerEffect]) {
        edit(requestID: id) { session, index in
            let request = session.requests.remove(at: index)
            effects.append(.reply(requestID: id, answer))
            let isNo = if case .say = answer { true } else { answer == .deny }
            effects.append(.sound(isNo ? .deny : .approve))
            // If nobody is there to take them any more, the user's own words wait for the next step.
            session.notes += request.own.map { .init(remark: $0, request: id) }
            session.lastEventAt = now
            session.state = .thinking
            session.headline = "Thinking…"
            if case .permission(let call, _) = request.subject {
                session.stage = call.stage.shortened
                if isNo {
                    // It never runs, so no hook reports its end.
                    session.finish(call, failed: true, at: now)
                } else {
                    session.state = .working
                    session.headline = call.sentence
                    session.allowed.append(call)
                }
            }
        }
    }

    // MARK: - Housekeeping

    private mutating func tidy(now: Date, _ effects: inout [AgentLedgerEffect]) {
        for session in sessions where session.requests.isEmpty {
            let rest = now.timeIntervalSince(session.lastEventAt)
            if session.phase.isBusy {
                if session.process == nil, rest >= Self.silence { remove(session.key, &effects) }
            } else if rest >= Self.finishedLifetime, !waitsForItsAgent(session) {
                remove(session.key, &effects)
            } else if session.state != .calling, rest >= Self.newsLifetime {
                edit(session.key) { $0.isQuiet = true }
            }
        }
    }

    /// The user's words wait in it, and its agent still runs. It leaves with the agent and not before, or the words would be lost.
    private func waitsForItsAgent(_ session: AgentSession) -> Bool { !session.notes.isEmpty && session.process != nil }

    private func nextSweep(now: Date) -> TimeInterval? {
        sessions.compactMap { session -> TimeInterval? in
            guard session.requests.isEmpty else { return nil }
            let lifetime: TimeInterval
            if session.phase.isBusy {
                guard session.process == nil else { return nil }
                lifetime = Self.silence
            } else {
                let isOld = session.isQuiet || session.state == .calling
                if isOld, waitsForItsAgent(session) { return nil }
                lifetime = isOld ? Self.finishedLifetime : Self.newsLifetime
            }
            return max(1, lifetime - now.timeIntervalSince(session.lastEventAt))
        }.min()
    }

    /// The front session stays in front while it has something to do or say. A request comes before that,
    /// but never in place of another one the user may be about to answer.
    private mutating func chooseFocus() {
        let front = sessions.first { $0.key == focus }
        if front == nil { (focus, isPicked) = (nil, false) }
        if let front, front.phase == .waiting { return }
        if let asking = sessions.filter({ $0.phase == .waiting }).min(by: { $0.lastEventAt < $1.lastEventAt }) {
            (focus, isPicked) = (asking.key, false)
            return
        }
        if let front, isPicked || isListening || front.phase.isBusy || front.phase == .calling { return }
        let next = sessions.max { ($0.phase.needsUser ? 2 : $0.phase.isBusy ? 1 : 0, $0.lastEventAt) < ($1.phase.needsUser ? 2 : $1.phase.isBusy ? 1 : 0, $1.lastEventAt) }
        if let next, front == nil || next.phase.isBusy || next.phase.needsUser || !next.isQuiet { focus = next.key }
    }

    private func activity(of board: AgentBoard) -> Activity {
        let priority: ActivityPriority = board.waiting > 0 || sessions.contains { $0.phase == .calling } ? .urgent : board.showsWhenClosed ? .active : .background
        return Activity(id: Self.activityID, source: Self.source, priority: priority, content: .agents(board),
                        startedAt: sessions.map(\.startedAt).min() ?? .distantPast, holdsPeek: board.front.request != nil)
    }

    private mutating func makeRoom(_ effects: inout [AgentLedgerEffect]) {
        guard sessions.count >= Self.maximumSessions else { return }
        let free = sessions.filter(\.requests.isEmpty), idle = free.contains { $0.notes.isEmpty } ? free.filter(\.notes.isEmpty) : free
        guard let oldest = (idle.filter { !$0.phase.isBusy }.isEmpty ? idle : idle.filter { !$0.phase.isBusy }).min(by: { $0.lastEventAt < $1.lastEventAt }) else { return }
        remove(oldest.key, &effects)
    }

    private mutating func remove(_ key: AgentSessionKey, _ effects: inout [AgentLedgerEffect]) {
        guard let index = index(of: key) else { return }
        var session = sessions.remove(at: index)
        release(&session, &effects)
        silence(&session, &effects)
    }

    private func release(_ session: inout AgentSession, _ effects: inout [AgentLedgerEffect]) {
        for request in session.requests { effects.append(.reply(requestID: request.id, .elsewhere)) }
        session.requests = []
        session.allowed = []
    }

    private func index(of key: AgentSessionKey) -> Int? { sessions.firstIndex { $0.key == key } }

    private mutating func edit(_ key: AgentSessionKey, _ change: (inout AgentSession) -> Void) {
        if let index = index(of: key) { change(&sessions[index]) }
    }

    private mutating func edit(requestID: String, _ change: (inout AgentSession, Int) -> Void) {
        for index in sessions.indices {
            if let request = sessions[index].requests.firstIndex(where: { $0.id == requestID }) { return change(&sessions[index], request) }
        }
    }

    static func project(_ folder: String) -> String? {
        // A worktree is named after its task; the project is the folder that holds the worktrees.
        let parts = folder.split(separator: "/").map(String.init)
        if let mark = parts.firstIndex(where: { $0 == ".worktrees" || $0 == "worktrees" }), parts.count > mark + 2 { return parts[mark + 1] }
        return parts.last
    }

    /// "42s", "4m 12s", "1h 5m"
    public static func length(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s" }
        if whole < 3600 { return whole % 60 == 0 ? "\(whole / 60)m" : "\(whole / 60)m \(whole % 60)s" }
        return "\(whole / 3600)h \(whole % 3600 / 60)m"
    }
}
