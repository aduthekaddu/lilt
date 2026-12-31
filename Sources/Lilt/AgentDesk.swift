import LiltCore
import Observation
import SwiftUI

/// What the user has open on the agents' page, beside what the agents do.
@MainActor
@Observable
final class AgentDesk {
    enum List: String { case tasks, files }

    /// The list that covers the work in one agent's card.
    private(set) var list: List?
    private var agent: AgentSessionKey?

    func list(of agent: AgentSessionKey) -> List? { agent == self.agent ? list : nil }

    /// Opens the list, or goes back to the work when it is open already.
    func toggle(_ list: List, of agent: AgentSessionKey) {
        (self.list, self.agent) = self.list(of: agent) == list ? (nil, nil) : (list, agent)
    }

    func closeList() { (list, agent) = (nil, nil) }

    // MARK: - Words for an agent

    struct Draft: Equatable {
        var words = ""
        /// The line of a change they are about.
        var line: AgentRemark.Line?
    }

    /// The agent whose card has the text field.
    private(set) var writingTo: AgentSessionKey?
    /// What that agent asked when the user began (`AgentRequest.asks`), so the words answer that and nothing that comes later.
    private(set) var answering: String?
    /// Words that are not sent yet. They are still there when the island opens again.
    private var drafts: [AgentSessionKey: Draft] = [:]
    /// Goes up whenever the field should take the keyboard again.
    private(set) var calls = 0

    func draft(for agent: AgentSessionKey) -> Draft { drafts[agent] ?? Draft() }

    /// Opens the text field in the agent's card.
    /// - Parameter line: The line the user pressed, in place of one from before.
    func write(to session: AgentSession, about line: AgentRemark.Line? = nil) {
        guard let reach = session.reach else { return }
        answering = if case .answer(let asked) = reach { asked } else { nil }
        writingTo = session.key
        if let line { drafts[session.key, default: Draft()].line = line }
        closeList()
        calls += 1
    }

    /// The first letters, typed before the field has the keyboard.
    func type(_ letters: String, to session: AgentSession) {
        if writingTo != session.key { write(to: session) } else { calls += 1 }
        if writingTo == session.key { drafts[session.key, default: Draft()].words += letters }
    }

    func change(_ words: String, for agent: AgentSessionKey) { drafts[agent, default: Draft()].words = words }
    func forgetLine(for agent: AgentSessionKey) { drafts[agent]?.line = nil }

    /// Closes the field. The words stay for the next time.
    func stopWriting() {
        if let writingTo, drafts[writingTo]?.words.isEmpty == true { drafts[writingTo] = nil }
        (writingTo, answering) = (nil, nil)
    }

    /// What to send, or nil when there is nothing. The field closes.
    func take(for agent: AgentSessionKey) -> (remark: AgentRemark, answering: String?)? {
        let draft = draft(for: agent), remark = AgentRemark(draft.words, line: draft.line), asked = answering
        guard !remark.words.isEmpty else { return nil }
        drafts[agent] = nil
        stopWriting()
        return (remark, asked)
    }
}

private struct AgentDeskKey: EnvironmentKey {
    static let defaultValue: AgentDesk? = nil
}

extension EnvironmentValues {
    var agentDesk: AgentDesk? {
        get { self[AgentDeskKey.self] }
        set { self[AgentDeskKey.self] = newValue }
    }
}
