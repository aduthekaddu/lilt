import Foundation

public enum AgentLedgerEvent: Equatable, Sendable {
    /// A hook reported. `requestID` names the connection that waits for an answer. `isInFront` is whether the
    /// user already looks at the agent's window.
    case hook(AgentHookEvent, requestID: String?, isInFront: Bool)
    case action(String)
    /// The agent stopped waiting: the user answered in its window, or it is gone.
    case requestGone(String)
    case processEnded(Int32)
    case branch(AgentSessionKey, String?)
    case limits(AgentLimits)
    case context(AgentSessionKey, Double)
    case sweep
    case releaseAll
}

public enum AgentLedgerEffect: Equatable, Sendable {
    case publish(Activity, alert: Bool)
    case end
    case reply(requestID: String, AgentAnswer)
    case jump(AgentPlace, folder: String?)
    case sound(SoundCue)
    case companion(CompanionEvent)
    /// Tell the ledger when this process ends.
    case watch(Int32)
    /// Send `.sweep` once, after this long. Replaces an earlier one.
    case sweep(after: TimeInterval?)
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
    private var focus: AgentSessionKey?
    /// The user chose the session in front.
    private var isPicked = false
    private var watched: Set<Int32> = []

    public init() {}

    public var board: AgentBoard? {
        guard let front = focus ?? sessions.first?.key else { return nil }
        return AgentBoard(sessions: sessions, focus: front, limits: limits)
    }

    public mutating func reduce(_ event: AgentLedgerEvent, now: Date) -> [AgentLedgerEffect] {
        var effects: [AgentLedgerEffect] = []
        let before = self
        var alert = false
        switch event {
        case .hook(let hook, let requestID, let isInFront):
            alert = take(hook, requestID: requestID, isInFront: isInFront, now: now, &effects)
        case .action(let id):
            guard let action = AgentAction(id: id, sessions: sessions) else { return [] }
            perform(action, now: now, &effects)
        case .requestGone(let id):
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
        }
        chooseFocus()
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

        switch hook.kind {
        case .started:
            if session.steps.isEmpty { session.state = .ready }
            session.isQuiet = !session.phase.isBusy

        case .prompt(let words):
            release(&session, &effects)
            session.state = .thinking
            session.headline = "Thinking…"
            // The last turn is over, so none of it is shown as if it were this one's.
            session.stage = words.map { .prompt($0) } ?? .idle
            session.steps = []
            session.diff = AgentDiffStats()
            if session.tasks?.isDone == true { session.tasks = nil }
            session.helpers = 0
            session.turnStartedAt = now
            session.turnEndedAt = nil
            session.isQuiet = false

        case .toolStarted(let call):
            resume(&session, now: now)
            session.state = .working
            begin(call, in: &session)
            // What its helpers do shows in the score, and the session keeps saying what it does itself.
            if !hook.isHelper {
                session.headline = call.sentence
                session.show(call.stage)
            }
            if let change = hook.tasks { session.tasks = change.applied(to: session.tasks) }

        case .toolEnded(let call, let failed):
            resume(&session, now: now)
            // The user allowed it in the agent's own window.
            session.requests.removeAll { request in
                guard case .permission(let asked, _) = request.subject, asked.name == call.name, asked.subject == call.subject else { return false }
                effects.append(.reply(requestID: request.id, .elsewhere))
                return true
            }
            finish(call, failed: failed, in: &session)
            if !hook.isHelper {
                session.state = .thinking
                session.headline = "Thinking…"
                session.show(call.stage)
            }
            if let diff = call.diff, !failed { session.diff.record(diff) }
            if let change = hook.tasks { session.tasks = change.applied(to: session.tasks) }

        case .helpers(let change):
            session.helpers = max(0, session.helpers + change)

        case .asked(let subject, let allowsAlways):
            guard let requestID else { return false }
            resume(&session, now: now)
            session.requests.append(AgentRequest(id: requestID, subject: subject, allowsAlways: allowsAlways))
            effects.append(.sound(.approval))
            return true

        case .calling(let words):
            // Agents also notify about what they already asked through a request.
            guard session.requests.isEmpty, session.state != .finished else { return false }
            session.state = .calling
            session.headline = words
            session.stage = .message(words)
            session.isQuiet = false
            guard !isInFront else { return false }
            effects.append(.sound(.approval))
            return true

        case .finished(let words):
            release(&session, &effects)
            session.state = .finished
            session.turnEndedAt = now
            session.headline = "Done in \(Self.length(session.turnLength(at: now)))"
            if let words { session.stage = .message(words) }
            settleSteps(&session)
            session.helpers = 0
            session.isQuiet = false
            effects.append(.companion(.agentFinished))
            guard !isInFront else { return false }
            effects.append(.sound(.agentDone))
            return true

        case .failed(let words):
            release(&session, &effects)
            session.state = .failed
            session.turnEndedAt = now
            session.headline = "Stopped early"
            session.stage = .failure(words)
            settleSteps(&session)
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
            settleSteps(&session)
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

    /// Work after the end of a turn: the agent went on without a new request from the user.
    private func resume(_ session: inout AgentSession, now: Date) {
        session.isQuiet = false
        guard session.turnEndedAt != nil else { return }
        session.turnEndedAt = nil
        session.turnStartedAt = now
        session.steps = []
        session.diff = AgentDiffStats()
    }

    private func begin(_ call: AgentToolCall, in session: inout AgentSession) {
        if let id = call.id, session.steps.contains(where: { $0.callID == id }) { return }
        session.steps.append(AgentStep(id: session.nextStep, work: call.work, outcome: .running, weight: AgentStep.weight(of: call), callID: call.id))
        session.nextStep += 1
        if session.steps.count > AgentSession.maximumSteps { session.steps.removeFirst() }
    }

    private func finish(_ call: AgentToolCall, failed: Bool, in session: inout AgentSession) {
        let match = session.steps.lastIndex { step in
            step.outcome == .running && (call.id != nil ? step.callID == call.id : step.work == call.work)
        }
        guard let match else {
            // Its start was never reported.
            if let id = call.id, session.steps.contains(where: { $0.callID == id }) { return }
            begin(call, in: &session)
            session.steps[session.steps.count - 1].outcome = failed ? .failed : .done
            return
        }
        session.steps[match].outcome = failed ? .failed : .done
        session.steps[match].weight = max(session.steps[match].weight, AgentStep.weight(of: call))
    }

    private func settleSteps(_ session: inout AgentSession) {
        for index in session.steps.indices where session.steps[index].outcome == .running { session.steps[index].outcome = .done }
    }

    // MARK: - The user

    private mutating func perform(_ action: AgentAction, now: Date, _ effects: inout [AgentLedgerEffect]) {
        switch action {
        case .allow(let id): answer(id, .allow, now: now, &effects)
        case .always(let id): answer(id, .always, now: now, &effects)
        case .deny(let id): answer(id, .deny, now: now, &effects)

        case .pick(let id, let option):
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

        case .send(let id):
            nextQuestion(id, now: now, &effects)

        case .jump(let key):
            guard let session = sessions.first(where: { $0.key == key }), let place = session.place else { return }
            effects.append(.jump(place, folder: session.folder))

        case .focus(let key):
            focus = key
            isPicked = true

        case .dismiss(let key):
            remove(key, &effects)
        }
    }

    private mutating func nextQuestion(_ id: String, now: Date, _ effects: inout [AgentLedgerEffect]) {
        guard let request = sessions.lazy.flatMap(\.requests).first(where: { $0.id == id }),
              case .questions(let questions, let picks, let position) = request.subject, !picks[position].isEmpty else { return }
        if position + 1 < questions.count {
            edit(requestID: id) { $0.requests[$1].subject = .questions(questions, picks: picks, position: position + 1) }
        } else {
            answer(id, .answers(zip(questions, picks).map { question, picked in picked.map { question.options[$0].label } }), now: now, &effects)
        }
    }

    private mutating func answer(_ id: String, _ answer: AgentAnswer, now: Date, _ effects: inout [AgentLedgerEffect]) {
        edit(requestID: id) { session, index in
            let request = session.requests.remove(at: index)
            effects.append(.reply(requestID: id, answer))
            effects.append(.sound(answer == .deny ? .deny : .approve))
            session.lastEventAt = now
            session.state = .thinking
            session.headline = "Thinking…"
            if case .permission(let call, _) = request.subject {
                session.stage = call.stage
                if answer != .deny {
                    session.state = .working
                    session.headline = call.sentence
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
            } else if rest >= Self.finishedLifetime {
                remove(session.key, &effects)
            } else if session.state != .calling, rest >= Self.newsLifetime {
                edit(session.key) { $0.isQuiet = true }
            }
        }
    }

    private func nextSweep(now: Date) -> TimeInterval? {
        sessions.compactMap { session -> TimeInterval? in
            guard session.requests.isEmpty else { return nil }
            let lifetime: TimeInterval
            if session.phase.isBusy {
                guard session.process == nil else { return nil }
                lifetime = Self.silence
            } else {
                lifetime = session.isQuiet || session.state == .calling ? Self.finishedLifetime : Self.newsLifetime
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
        if let front, isPicked || front.phase.isBusy || front.phase == .calling { return }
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
        let idle = sessions.filter(\.requests.isEmpty)
        guard let oldest = (idle.filter { !$0.phase.isBusy }.isEmpty ? idle : idle.filter { !$0.phase.isBusy }).min(by: { $0.lastEventAt < $1.lastEventAt }) else { return }
        remove(oldest.key, &effects)
    }

    private mutating func remove(_ key: AgentSessionKey, _ effects: inout [AgentLedgerEffect]) {
        guard let index = index(of: key) else { return }
        var session = sessions.remove(at: index)
        release(&session, &effects)
    }

    private func release(_ session: inout AgentSession, _ effects: inout [AgentLedgerEffect]) {
        for request in session.requests { effects.append(.reply(requestID: request.id, .elsewhere)) }
        session.requests = []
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
