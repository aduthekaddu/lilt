import Foundation

public enum AgentPhase: String, Sendable, CaseIterable {
    /// Started, and nothing asked of it yet.
    case ready
    case thinking, working
    /// It waits for an answer the island can give.
    case waiting
    /// It waits for something only its own window can give.
    case calling
    case finished, failed

    public var isBusy: Bool { self == .thinking || self == .working }
    public var needsUser: Bool { self == .waiting || self == .calling }
}

/// One session of a coding agent, as the island shows it.
public struct AgentSession: Equatable, Sendable, Identifiable {
    /// The score shows the newest of these that fit.
    public static let maximumSteps = 60

    public let key: AgentSessionKey
    public var project: String
    public var folder: String?
    public var branch: String?
    public var model: String?
    public var headline = "Ready"
    public var stage: AgentStage = .idle
    public var steps: [AgentStep] = []
    /// All of the turn's calls, for its tune.
    public internal(set) var run = AgentRun()
    public var diff = AgentDiffStats()
    public var tasks: AgentTasks?
    /// How many agents work for it at the moment.
    public var helpers = 0
    /// How full its memory is, 0...1, when the agent says.
    public var context: Double?
    public var place: AgentPlace?
    /// What it waits for, oldest first. The first is on screen.
    public var requests: [AgentRequest] = []
    public var startedAt: Date
    public var turnStartedAt: Date
    public var lastEventAt: Date
    /// Set while no turn is running.
    public var turnEndedAt: Date?
    /// It has had nothing to say for a while, so the closed island does not show it.
    public var isQuiet = false
    var state: AgentPhase = .ready
    var process: Int32?
    var nextStep = 0
    /// Calls the user allowed on the island that have not ended yet.
    var allowed: [AgentToolCall] = []
    /// What the user typed that the agent has not heard yet, oldest first.
    public var remarks: [AgentRemark] { notes.compactMap { $0.request == nil ? $0.remark : nil } }

    /// Each note keeps its place until its connection takes it. A failed write makes it available again.
    struct Note: Equatable, Sendable {
        let remark: AgentRemark
        var request: String?
    }
    var notes: [Note] = []
    /// The agent's last words as it wrote them. `stage` has what the card shows of them. Nil when they did not come whole.
    public internal(set) var answer: String?
    var pendingTurn: PendingTurn?
    /// The connection of a hook that stays after the end of a turn, to wake the agent with the user's words.
    var ear: String?
    /// Whether its own turn is over. What its helpers do after that does not start another.
    var isResting = false

    public var id: AgentSessionKey { key }
    public var request: AgentRequest? { requests.first }
    /// A waiting request comes before whatever the session did last.
    public var phase: AgentPhase { requests.isEmpty ? state : .waiting }

    /// How words typed now get to the agent, or nil when only its own window takes them.
    public var reach: AgentReach? {
        guard key.hearsWords else { return nil }
        if let request { return .answer(request.asks) }
        // Its own turn can be over while a helper still works.
        if ear != nil, isResting || !state.isBusy { return .wake }
        return state.isBusy ? .nextStep : nil
    }

    /// As many of the words that wait as one hook can carry.
    mutating func takeRemarks(for request: String) -> [AgentRemark] {
        var heard: [AgentRemark] = []
        for index in notes.indices where notes[index].request == nil {
            let remark = notes[index].remark
            if !heard.isEmpty, AgentRemark.told(heard + [remark]).count > AgentRemark.mostInOneHook { break }
            notes[index].request = request
            heard.append(remark)
        }
        return heard
    }

    /// Only the latest turn can change back if the agent misses the words that kept it going or woke it.
    struct PendingTurn: Equatable, Sendable {
        let request: String
        indirect enum Recovery: Equatable, Sendable {
            case finish(AgentStage?, isInFront: Bool)
            case restore(AgentSession)
        }
        let recovery: Recovery
    }

    public init(key: AgentSessionKey, project: String, folder: String? = nil, startedAt: Date) {
        self.key = key
        self.project = project
        self.folder = folder
        self.startedAt = startedAt
        turnStartedAt = startedAt
        lastEventAt = startedAt
    }

    /// Reading and searching have little to show, so they leave the last change or command of the turn on screen.
    mutating func show(_ new: AgentStage) {
        if case .tool = new {
            switch stage {
            case .diff, .command: return
            default: break
            }
        }
        stage = new.shortened
    }

    mutating func begin(_ call: AgentToolCall, isHelper: Bool = false) {
        if let id = call.id, steps.contains(where: { $0.callID == id }) { return }
        steps.append(AgentStep(id: nextStep, work: call.work, outcome: .running, weight: AgentStep.weight(of: call), callID: call.id, isHelper: isHelper))
        nextStep += 1
        if steps.count > Self.maximumSteps { steps.removeFirst() }
    }

    mutating func finish(_ call: AgentToolCall, failed: Bool, isHelper: Bool = false, at date: Date) {
        let match = steps.lastIndex { step in
            step.outcome == .running && (call.id != nil ? step.callID == call.id : step.work == call.work)
        }
        guard let match else {
            // Its start was never reported.
            if let id = call.id, steps.contains(where: { $0.callID == id }) { return }
            begin(call, isHelper: isHelper)
            steps[steps.count - 1].outcome = failed ? .failed : .done
            run.record(steps[steps.count - 1], start: turnStartedAt, end: date)
            return
        }
        steps[match].outcome = failed ? .failed : .done
        steps[match].weight = max(steps[match].weight, AgentStep.weight(of: call))
        run.record(steps[match], start: turnStartedAt, end: date)
    }

    /// The turn is over, so nothing runs any more.
    mutating func settle(at date: Date) {
        for index in steps.indices where steps[index].outcome == .running {
            steps[index].outcome = .done
            run.record(steps[index], start: turnStartedAt, end: date)
        }
    }

    /// Nothing of the last turn is shown or heard as if it were this one's.
    mutating func startTurn(at date: Date) {
        steps = []
        run = AgentRun()
        diff = AgentDiffStats()
        turnStartedAt = date
        turnEndedAt = nil
    }

    /// How long the turn has taken so far, or took.
    public func turnLength(at date: Date) -> TimeInterval { max(0, (turnEndedAt ?? date).timeIntervalSince(turnStartedAt)) }
}

/// Every session, and the one in front.
public struct AgentBoard: Equatable, Sendable {
    public var sessions: [AgentSession]
    public var focus: AgentSessionKey
    public var limits: [AgentLimits]
    public var tunes: AgentTuneRules
    /// The tune that plays, always one of the session in front.
    public var playback: AgentPlayback?

    public init(sessions: [AgentSession], focus: AgentSessionKey, limits: [AgentLimits] = [], tunes: AgentTuneRules = AgentTuneRules(), playback: AgentPlayback? = nil) {
        self.sessions = sessions
        self.focus = focus
        self.limits = limits
        self.tunes = tunes
        self.playback = playback
    }

    /// Never empty: a board without sessions is not published.
    public var front: AgentSession { sessions.first { $0.key == focus } ?? sessions[0] }
    /// The same board with another session in front.
    public func showing(_ key: AgentSessionKey) -> AgentBoard {
        AgentBoard(sessions: sessions, focus: key, limits: limits, tunes: tunes, playback: playback?.agent == key ? playback : nil)
    }

    /// The session to view after one was picked, now that the board has changed; nil for the one in front. A new request
    /// comes into view, but not in place of one the user may be about to answer. Once that one is answered, the next that
    /// waits comes.
    public func stillViewed(_ viewed: AgentSessionKey, since old: AgentBoard) -> AgentSessionKey? {
        func asks(_ key: AgentSessionKey, in board: AgentBoard) -> String? { board.sessions.first { $0.key == key }?.request?.asks }
        guard sessions.contains(where: { $0.key == viewed }) else { return nil }
        guard asks(viewed, in: self) == nil, let next = front.request?.asks else { return viewed }
        if asks(viewed, in: old) != nil || next != old.front.request?.asks { return nil }
        // The ledger keeps the one that has waited longest in front, and the user has just gone from that one.
        return sessions.first { $0.request != nil && $0.request?.asks != asks($0.key, in: old) }?.key ?? viewed
    }

    public var showsWhenClosed: Bool { playback != nil || sessions.contains { !$0.isQuiet } }
    public var waiting: Int { sessions.reduce(0) { $0 + $1.requests.count } }
    public var busy: Int { sessions.count { $0.phase.isBusy } }
    /// The limits of the agent in front.
    public var frontLimits: AgentLimits? { limits.first { $0.agent == focus.agent } }

    /// What the front session offers, in the order of the number keys.
    public var actions: [ActivityAction] {
        if let request = front.request {
            // The way to the window that can allow it stands where Allow does.
            return (request.allow == .inItsWindow ? handOver.map { [$0] } ?? [] : []) + AgentAction.answers(to: request)
        }
        guard let place = front.place else { return [] }
        return [ActivityAction(id: AgentAction.jump(focus).id, title: place.name, symbol: "arrow.up.forward", role: .normal)]
    }

    /// What the page offers beside them: another session, or to put one away.
    public var sideActions: [ActivityAction] {
        sessions.flatMap { session in
            [ActivityAction(id: AgentAction.focus(session.key).id, title: "Show \(session.project)", symbol: nil, role: .normal),
             ActivityAction(id: AgentAction.dismiss(session.key).id, title: "Put \(session.project) away", symbol: "xmark", role: .normal)]
        } + [answerElsewhere, tuneAction].compactMap(\.self)
    }

    /// The way to the agent's own window, unless it is among `actions`.
    public var answerElsewhere: ActivityAction? { front.request?.allow == .inItsWindow ? nil : handOver }

    /// Hands what the front session asks over to the agent's own window.
    private var handOver: ActivityAction? {
        guard front.request != nil, let place = front.place else { return nil }
        return ActivityAction(id: AgentAction.jump(focus).id, title: "Answer in \(place.name)", symbol: "arrow.up.forward", role: .normal)
    }
}

/// A press on the agents' page. The id names the request it was drawn for, and which of its questions
/// (`AgentRequest.asks`), so a press meant for one can never answer the next.
public enum AgentAction: Equatable, Sendable {
    case allow(String), always(String), deny(String)
    case pick(String, Int)
    case send(String)
    case jump(AgentSessionKey), focus(AgentSessionKey), dismiss(AgentSessionKey)
    /// The tune of the session's last turn.
    case play(AgentSessionKey), hush(AgentSessionKey)

    public var id: String {
        switch self {
        case .allow(let request): "allow:\(request)"
        case .always(let request): "always:\(request)"
        case .deny(let request): "deny:\(request)"
        case .pick(let request, let option): "pick\(option):\(request)"
        case .send(let request): "send:\(request)"
        case .jump(let key): "jump:\(key.rawValue)"
        case .focus(let key): "focus:\(key.rawValue)"
        case .dismiss(let key): "dismiss:\(key.rawValue)"
        case .play(let key): "play:\(key.rawValue)"
        case .hush(let key): "hush:\(key.rawValue)"
        }
    }

    public init?(id: String, sessions: [AgentSession]) {
        guard let colon = id.firstIndex(of: ":") else { return nil }
        let verb = String(id[..<colon]), rest = String(id[id.index(after: colon)...])
        let key = sessions.first { $0.key.rawValue == rest }?.key
        switch verb {
        case "allow": self = .allow(rest)
        case "always": self = .always(rest)
        case "deny": self = .deny(rest)
        case "send": self = .send(rest)
        case "jump": guard let key else { return nil }; self = .jump(key)
        case "focus": guard let key else { return nil }; self = .focus(key)
        case "dismiss": guard let key else { return nil }; self = .dismiss(key)
        case "play": guard let key else { return nil }; self = .play(key)
        case "hush": guard let key else { return nil }; self = .hush(key)
        default:
            guard verb.hasPrefix("pick"), let option = Int(verb.dropFirst(4)) else { return nil }
            self = .pick(rest, option)
        }
    }

    static func answers(to request: AgentRequest) -> [ActivityAction] {
        switch request.subject {
        case .permission(_, let warning):
            var all: [ActivityAction] = []
            if request.allow != .inItsWindow { all.append(ActivityAction(id: allow(request.id).id, title: "Allow", symbol: "checkmark", role: .normal)) }
            // What is hard to take back is allowed one at a time.
            if request.allow == .always, warning == nil { all.append(ActivityAction(id: always(request.id).id, title: "Always", symbol: "checkmark.circle", role: .normal)) }
            all.append(ActivityAction(id: deny(request.id).id, title: "Deny", symbol: "xmark", role: .destructive))
            return all
        case .plan:
            return [ActivityAction(id: allow(request.id).id, title: "Start", symbol: "play.fill", role: .normal),
                    ActivityAction(id: deny(request.id).id, title: "Keep planning", symbol: "pencil", role: .normal)]
        case .questions:
            guard let question = request.question else { return [] }
            var all = question.options.enumerated().map { index, option in
                ActivityAction(id: pick(request.asks, index).id, title: option.label,
                               symbol: question.allowsSeveral ? (request.picked.contains(index) ? "checkmark.square.fill" : "square") : nil, role: .normal)
            }
            if question.allowsSeveral { all.append(ActivityAction(id: send(request.asks).id, title: "Done", symbol: "arrow.right", role: .normal)) }
            return all
        }
    }
}
