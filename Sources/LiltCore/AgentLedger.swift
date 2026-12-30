import Foundation

/// Action identifiers offered by an AI coding agent activity in the peek and expanded card.
public enum AgentActionID {
    public static let allow = "allow"
    public static let always = "always"
    public static let deny = "deny"
    public static let terminal = "terminal"
    public static let dismiss = "dismiss"
}

/// Side effects requested by `AgentLedger` after reducing a hook event or user action.
public enum AgentLedgerEffect: Equatable, Sendable {
    case publish(Activity, alert: Bool)
    case end(ActivityID)
    case replyApproval(requestID: String, decision: AgentApprovalDecision, wireFormat: AgentWireFormat, suggestionsJSON: String?)
    case openTerminal(bundleID: String)
    case sound(SoundCue)
    case companion(CompanionEvent)
    /// Schedules a single one-shot stale-session sweep after `after` seconds.
    case scheduleSweep(after: TimeInterval)
}

/// Pure, deterministic state machine managing concurrent AI coding agent sessions,
/// a FIFO approval queue across sessions, live diff tallies, and automatic expiry.
public struct AgentLedger: Equatable, Sendable {
    public static let source = "agent"
    public static let maxSessions = 12
    public static let maxRecentSteps = 4
    public static let finishedLifetime: TimeInterval = 22
    public static let errorLifetime: TimeInterval = 35
    public static let idleSessionTimeout: TimeInterval = 10 * 60

    public struct Session: Equatable, Sendable {
        public var id: String
        public var kind: AgentKind
        public var project: String
        public var cwd: String?
        public var phase: AgentPhase
        public var statusLine: String
        public var detailLine: String?
        public var diff: AgentDiffStats
        public var recentSteps: [AgentStep]
        public var terminal: TerminalTarget?
        public var startedAt: Date
        public var lastActivityAt: Date
        public var expiresAt: Date?
        var countedToolUseIDs: [String]
        var nextStepSerial: Int

        public var activityID: ActivityID { ActivityID("agent:\(id)") }
    }

    struct PendingApproval: Equatable, Sendable {
        var requestID: String
        var sessionID: String
        var tool: String
        var detail: String
        var wireFormat: AgentWireFormat
        var suggestionsJSON: String?
        var supportsAlways: Bool
    }

    public private(set) var sessions: [String: Session] = [:]
    private var approvalQueue: [PendingApproval] = []

    public init() {}

    public var hasWaitingSession: Bool {
        !approvalQueue.isEmpty || sessions.values.contains { $0.phase.needsAttention }
    }

    public var hasBusySession: Bool {
        sessions.values.contains { $0.phase.isBusy }
    }

    public var pendingApprovalCount: Int {
        approvalQueue.count
    }

    @discardableResult
    public mutating func handle(_ event: AgentHookEvent, approvalRequestID: String? = nil, now: Date) -> [AgentLedgerEffect] {
        var effects: [AgentLedgerEffect] = []

        if case .sessionEnd = event.kind {
            if let removed = sessions.removeValue(forKey: event.sessionID) {
                releaseApprovals(forSession: event.sessionID, decision: .fallbackToTerminal, into: &effects)
                effects.append(.end(removed.activityID))
                republishQueuedApprovals(now: now, into: &effects)
            }
            scheduleSweepIfNeeded(now: now, into: &effects)
            return effects
        }

        // Evict oldest non-waiting session if at capacity.
        if sessions[event.sessionID] == nil, sessions.count >= Self.maxSessions {
            if let victim = sessions.values
                .filter({ !hasPendingApproval(sessionID: $0.id) })
                .min(by: { $0.lastActivityAt < $1.lastActivityAt }) {
                sessions.removeValue(forKey: victim.id)
                effects.append(.end(victim.activityID))
            }
        }

        var session = sessions[event.sessionID] ?? Session(
            id: event.sessionID,
            kind: event.agent,
            project: projectName(cwd: event.cwd, agent: event.agent),
            cwd: event.cwd,
            phase: .thinking,
            statusLine: "Starting session",
            detailLine: nil,
            diff: AgentDiffStats(),
            recentSteps: [],
            terminal: event.terminal,
            startedAt: now,
            lastActivityAt: now,
            expiresAt: nil,
            countedToolUseIDs: [],
            nextStepSerial: 1
        )

        if let cwd = event.cwd, !cwd.isEmpty {
            session.cwd = cwd
            session.project = projectName(cwd: cwd, agent: event.agent)
        }
        if let terminal = event.terminal {
            session.terminal = terminal
        }
        session.lastActivityAt = now
        session.expiresAt = nil

        var shouldAlert = false

        switch event.kind {
        case .sessionStart:
            session.phase = .thinking
            session.statusLine = "Session ready"
            session.detailLine = session.cwd

        case .prompt:
            releaseApprovals(forSession: session.id, decision: .fallbackToTerminal, into: &effects)
            session.phase = .thinking
            session.statusLine = "Thinking…"
            session.detailLine = nil

        case .toolStart(let tool, let detail, let toolUseID, let diff):
            session.phase = .working
            session.statusLine = tool
            session.detailLine = detail == tool ? nil : detail
            if let diff { recordDiff(diff, toolUseID: toolUseID, into: &session) }
            appendStep(tool: tool, detail: detail, failed: false, into: &session)

        case .toolEnd(let tool, let detail, let toolUseID, let failed, let diff):
            session.phase = .working
            session.statusLine = failed ? "\(tool) failed" : "Thinking…"
            session.detailLine = detail == tool ? nil : detail
            if let diff { recordDiff(diff, toolUseID: toolUseID, into: &session) }
            if failed {
                appendStep(tool: tool, detail: detail, failed: true, into: &session)
            }

        case .permissionRequest(let tool, let detail, let suggestionsJSON):
            // Replace any earlier un-replied request for this same session cleanly.
            releaseApprovals(forSession: session.id, decision: .fallbackToTerminal, into: &effects)
            let reqID = approvalRequestID ?? UUID().uuidString
            let supportsAlways = event.agent.wireFormat == .claude || event.agent.wireFormat == .opencode
            approvalQueue.append(PendingApproval(
                requestID: reqID,
                sessionID: session.id,
                tool: tool,
                detail: detail,
                wireFormat: event.agent.wireFormat,
                suggestionsJSON: suggestionsJSON,
                supportsAlways: supportsAlways
            ))
            session.phase = .waitingApproval
            session.statusLine = "Allow \(tool)?"
            session.detailLine = detail == tool ? nil : detail
            shouldAlert = true
            effects.append(.sound(.approval))

        case .notification(let title, let message):
            session.phase = .waitingQuestion
            session.statusLine = title ?? "Needs attention"
            session.detailLine = message
            shouldAlert = true
            effects.append(.sound(.approval))

        case .stopped(let message):
            releaseApprovals(forSession: session.id, decision: .fallbackToTerminal, into: &effects)
            session.phase = .finished
            session.statusLine = "Finished"
            session.detailLine = message ?? (session.diff.hasChanges ? "Changed \(session.diff.summary)" : nil)
            session.expiresAt = now.addingTimeInterval(Self.finishedLifetime)
            shouldAlert = true
            effects.append(.sound(.agentDone))
            effects.append(.companion(.agentFinished))

        case .error(let message):
            releaseApprovals(forSession: session.id, decision: .fallbackToTerminal, into: &effects)
            session.phase = .error
            session.statusLine = "Stopped with error"
            session.detailLine = message
            session.expiresAt = now.addingTimeInterval(Self.errorLifetime)
            shouldAlert = true
            effects.append(.sound(.agentError))
            effects.append(.companion(.agentFailed))

        case .sessionEnd:
            break
        }

        sessions[session.id] = session
        effects.append(.publish(activity(for: session), alert: shouldAlert))
        republishQueuedApprovals(excluding: session.id, now: now, into: &effects)
        scheduleSweepIfNeeded(now: now, into: &effects)
        return effects
    }

    @discardableResult
    public mutating func perform(actionID: String, on activityID: ActivityID, now: Date) -> [AgentLedgerEffect] {
        guard let sessionID = sessionID(for: activityID), var session = sessions[sessionID] else { return [] }
        var effects: [AgentLedgerEffect] = []

        switch actionID {
        case AgentActionID.allow, AgentActionID.always, AgentActionID.deny:
            guard let index = approvalQueue.firstIndex(where: { $0.sessionID == sessionID }) else { return [] }
            let pending = approvalQueue.remove(at: index)
            let decision: AgentApprovalDecision = switch actionID {
            case AgentActionID.always: .always
            case AgentActionID.deny: .deny
            default: .allow
            }
            effects.append(.replyApproval(
                requestID: pending.requestID,
                decision: decision,
                wireFormat: pending.wireFormat,
                suggestionsJSON: pending.suggestionsJSON
            ))
            effects.append(.sound(decision == .deny ? .deny : .approve))
            session.phase = .working
            session.statusLine = decision == .deny ? "Denied \(pending.tool)" : "Running \(pending.tool)…"
            session.detailLine = pending.detail == pending.tool ? nil : pending.detail
            session.lastActivityAt = now
            sessions[sessionID] = session
            effects.append(.publish(activity(for: session), alert: false))
            republishQueuedApprovals(now: now, into: &effects)

        case AgentActionID.terminal:
            if let bundleID = session.terminal?.bundleID {
                effects.append(.openTerminal(bundleID: bundleID))
            }

        case AgentActionID.dismiss:
            return dismiss(activityID, now: now)

        default:
            break
        }

        scheduleSweepIfNeeded(now: now, into: &effects)
        return effects
    }

    @discardableResult
    public mutating func dismiss(_ activityID: ActivityID, now: Date) -> [AgentLedgerEffect] {
        guard let sessionID = sessionID(for: activityID), let removed = sessions.removeValue(forKey: sessionID) else { return [] }
        var effects: [AgentLedgerEffect] = []
        releaseApprovals(forSession: sessionID, decision: .fallbackToTerminal, into: &effects)
        effects.append(.end(removed.activityID))
        republishQueuedApprovals(now: now, into: &effects)
        scheduleSweepIfNeeded(now: now, into: &effects)
        return effects
    }

    /// Called when a blocking `lilt hook` client disconnects (for example, the user answered in
    /// their terminal or pressed Ctrl-C). Clears the approval prompt immediately.
    @discardableResult
    public mutating func clientDisconnected(requestID: String, now: Date) -> [AgentLedgerEffect] {
        guard let index = approvalQueue.firstIndex(where: { $0.requestID == requestID }) else { return [] }
        let removed = approvalQueue.remove(at: index)
        var effects: [AgentLedgerEffect] = []
        if var session = sessions[removed.sessionID] {
            session.phase = .working
            session.statusLine = "Handled in terminal"
            session.lastActivityAt = now
            sessions[removed.sessionID] = session
            effects.append(.publish(activity(for: session), alert: false))
        }
        republishQueuedApprovals(now: now, into: &effects)
        scheduleSweepIfNeeded(now: now, into: &effects)
        return effects
    }

    /// Ends expired finished/error sessions and abandoned silent sessions.
    @discardableResult
    public mutating func sweep(now: Date) -> [AgentLedgerEffect] {
        var effects: [AgentLedgerEffect] = []
        var expiredIDs: [String] = []
        for (id, session) in sessions {
            if hasPendingApproval(sessionID: id) { continue }
            if let expiresAt = session.expiresAt, now >= expiresAt {
                expiredIDs.append(id)
            } else if now.timeIntervalSince(session.lastActivityAt) >= Self.idleSessionTimeout {
                expiredIDs.append(id)
            }
        }
        for id in expiredIDs {
            if let removed = sessions.removeValue(forKey: id) {
                effects.append(.end(removed.activityID))
            }
        }
        scheduleSweepIfNeeded(now: now, into: &effects)
        return effects
    }

    /// Releases every pending blocking approval with a terminal fallback (used on app shutdown or toggle off).
    @discardableResult
    public mutating func releaseAll() -> [AgentLedgerEffect] {
        var effects: [AgentLedgerEffect] = []
        for pending in approvalQueue {
            effects.append(.replyApproval(
                requestID: pending.requestID,
                decision: .fallbackToTerminal,
                wireFormat: pending.wireFormat,
                suggestionsJSON: pending.suggestionsJSON
            ))
        }
        approvalQueue.removeAll()
        for session in sessions.values {
            effects.append(.end(session.activityID))
        }
        sessions.removeAll()
        return effects
    }

    // MARK: - Activity Projection

    public func activity(for session: Session) -> Activity {
        let approval = approvalSnapshot(for: session.id)
        let actions = actionsFor(session: session, approval: approval)
        let content = AgentActivityContent(
            sessionID: session.id,
            kind: session.kind,
            project: session.project,
            cwd: session.cwd,
            phase: session.phase,
            statusLine: session.statusLine,
            detailLine: session.detailLine,
            diff: session.diff,
            recentSteps: session.recentSteps,
            pendingApproval: approval,
            terminalBundleID: session.terminal?.bundleID,
            terminalName: session.terminal?.name,
            actions: actions
        )
        let priority: ActivityPriority = switch session.phase {
        case .waitingApproval, .waitingQuestion: .urgent
        case .working, .thinking, .finished, .error: .active
        }
        return Activity(
            id: session.activityID,
            source: Self.source,
            priority: priority,
            content: .agent(content),
            startedAt: session.startedAt,
            expiresAt: session.expiresAt,
            holdsPeek: approval != nil
        )
    }

    private func approvalSnapshot(for sessionID: String) -> AgentApproval? {
        guard let idx = approvalQueue.firstIndex(where: { $0.sessionID == sessionID }) else { return nil }
        let item = approvalQueue[idx]
        return AgentApproval(
            requestID: item.requestID,
            tool: item.tool,
            detail: item.detail,
            supportsAlways: item.supportsAlways,
            queuePosition: idx + 1,
            queueCount: approvalQueue.count
        )
    }

    private func actionsFor(session: Session, approval: AgentApproval?) -> [ActivityAction] {
        if let approval {
            var list: [ActivityAction] = [
                ActivityAction(id: AgentActionID.allow, title: "Allow", symbol: "checkmark", role: .primary),
            ]
            if approval.supportsAlways {
                list.append(ActivityAction(id: AgentActionID.always, title: "Always", symbol: "checkmark.seal", role: .normal))
            }
            list.append(ActivityAction(id: AgentActionID.deny, title: "Deny", symbol: "xmark", role: .destructive))
            return list
        }
        var list: [ActivityAction] = []
        if let terminal = session.terminal {
            list.append(ActivityAction(id: AgentActionID.terminal, title: terminal.name, symbol: "arrow.up.forward.app", role: .primary))
        }
        list.append(ActivityAction(id: AgentActionID.dismiss, title: "Dismiss", symbol: "xmark", role: .normal))
        return list
    }

    // MARK: - Helpers

    private func sessionID(for activityID: ActivityID) -> String? {
        guard activityID.rawValue.hasPrefix("agent:") else { return nil }
        return String(activityID.rawValue.dropFirst("agent:".count))
    }

    private func hasPendingApproval(sessionID: String) -> Bool {
        approvalQueue.contains { $0.sessionID == sessionID }
    }

    private mutating func releaseApprovals(forSession sessionID: String, decision: AgentApprovalDecision,
                                           into effects: inout [AgentLedgerEffect]) {
        for pending in approvalQueue where pending.sessionID == sessionID {
            effects.append(.replyApproval(
                requestID: pending.requestID,
                decision: decision,
                wireFormat: pending.wireFormat,
                suggestionsJSON: pending.suggestionsJSON
            ))
        }
        approvalQueue.removeAll { $0.sessionID == sessionID }
    }

    private mutating func republishQueuedApprovals(excluding excludedSessionID: String? = nil, now: Date,
                                                   into effects: inout [AgentLedgerEffect]) {
        for pending in approvalQueue where pending.sessionID != excludedSessionID {
            if let session = sessions[pending.sessionID] {
                effects.append(.publish(activity(for: session), alert: false))
            }
        }
    }

    private func scheduleSweepIfNeeded(now: Date, into effects: inout [AgentLedgerEffect]) {
        var soonest: TimeInterval?
        for (id, session) in sessions {
            if hasPendingApproval(sessionID: id) { continue }
            let deadline = session.expiresAt ?? session.lastActivityAt.addingTimeInterval(Self.idleSessionTimeout)
            let delay = max(1, deadline.timeIntervalSince(now))
            soonest = soonest.map { min($0, delay) } ?? delay
        }
        if let soonest {
            effects.append(.scheduleSweep(after: soonest))
        }
    }

    private func recordDiff(_ diff: AgentHookEvent.DiffDelta, toolUseID: String?, into session: inout Session) {
        if let toolUseID, !toolUseID.isEmpty {
            if session.countedToolUseIDs.contains(toolUseID) { return }
            session.countedToolUseIDs.append(toolUseID)
            if session.countedToolUseIDs.count > 64 {
                session.countedToolUseIDs.removeFirst(session.countedToolUseIDs.count - 64)
            }
        }
        session.diff.record(added: diff.added, removed: diff.removed, file: diff.file)
    }

    private func appendStep(tool: String, detail: String, failed: Bool, into session: inout Session) {
        let step = AgentStep(id: "\(session.nextStepSerial)", tool: tool, detail: detail, failed: failed)
        session.nextStepSerial += 1
        session.recentSteps.append(step)
        if session.recentSteps.count > Self.maxRecentSteps {
            session.recentSteps.removeFirst(session.recentSteps.count - Self.maxRecentSteps)
        }
    }

    private func projectName(cwd: String?, agent: AgentKind) -> String {
        guard let cwd, !cwd.isEmpty else { return agent.displayName }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty || name == "/" ? agent.displayName : name
    }
}
