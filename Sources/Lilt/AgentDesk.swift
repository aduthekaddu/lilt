import AppKit
import LiltCore
import Observation
import SwiftUI

/// What the user has open on the agents' page, beside what the agents do.
@MainActor
@Observable
final class AgentDesk {
    enum List: String { case tasks, files }

    /// Whether the user can write here. A piece never takes the keyboard, so its page offers no reply.
    let takesWords: Bool

    init(takesWords: Bool = true) { self.takesWords = takesWords }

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
        /// What the agent asked when the user began (`AgentRequest.asks`), so the words answer that and nothing that comes later, also
        /// when the field was closed in between. Nil for a note.
        var answering: String?
    }

    /// The agent whose card has the text field.
    private(set) var writingTo: AgentSessionKey? {
        didSet { if oldValue != writingTo { onWritingChange?() } }
    }
    @ObservationIgnored var onWritingChange: (() -> Void)?
    /// What the words in the field answer.
    var answering: String? { writingTo.flatMap { drafts[$0]?.answering } }
    /// Words that are not sent yet. They are still there when the island opens again.
    private var drafts: [AgentSessionKey: Draft] = [:]
    /// Goes up whenever the field should take the keyboard again.
    private(set) var calls = 0

    func draft(for agent: AgentSessionKey) -> Draft { drafts[agent] ?? Draft() }

    /// Opens the text field in the agent's card.
    /// - Parameter line: The line the user pressed, in place of one from before.
    func write(to session: AgentSession, about line: AgentRemark.Line? = nil) {
        guard session.reach != nil else { return }
        if AgentRemark(draft(for: session.key).words).words.isEmpty { change("", for: session) }
        if writingTo != session.key { keys = [] }
        writingTo = session.key
        if let line { drafts[session.key, default: Draft()].line = line }
        closeList()
        calls += 1
    }

    /// Whose words the last letter went to, and when.
    private var last: (agent: AgentSessionKey, at: TimeInterval)?
    /// Tests replace it.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// The user is in the middle of words for an agent that is no longer in view, so the next keys are not for the one that is.
    /// They count again after a second without any.
    func isMidWord(besides agent: AgentSessionKey?) -> Bool {
        guard let last, last.agent != agent, uptime() - last.at < 1 else { return false }
        self.last?.at = uptime()
        return true
    }

    /// The user goes to another page, so the next keys are for what is there.
    func leaveWord() { last = nil }

    /// Keys that wait for the field, because only it can make a letter of them.
    @ObservationIgnored private var keys: [NSEvent] = []

    /// The first letters, typed before the field has the keyboard.
    /// - Parameter isPart: The key is only a part of a letter: an accent, or one for an input method.
    func type(_ letters: String, key: NSEvent? = nil, isPart: Bool = false, to session: AgentSession) {
        last = (session.key, uptime())
        if writingTo != session.key { write(to: session) } else { calls += 1 }
        guard writingTo == session.key else { return }
        // Behind a key that waits every other one waits too, or they would change places.
        if let key, isPart || !keys.isEmpty { keys.append(key) } else { drafts[session.key, default: Draft()].words += letters }
    }

    func takeKeys() -> [NSEvent] {
        defer { keys = [] }
        return keys
    }

    func change(_ words: String, for session: AgentSession) {
        var draft = draft(for: session.key)
        draft.words = words
        // With nothing written, the next words are for what is there now.
        if AgentRemark(words).words.isEmpty { draft.answering = if case .answer(let asked) = session.reach { asked } else { nil } }
        drafts[session.key] = draft
        if !words.isEmpty { last = (session.key, uptime()) }
    }

    func forgetLine(for agent: AgentSessionKey) { drafts[agent]?.line = nil }

    /// Closes the field. The words stay for the next time.
    func stopWriting() {
        if let writingTo, drafts[writingTo]?.words.isEmpty == true { drafts[writingTo] = nil }
        (writingTo, keys) = (nil, [])
    }

    /// What to send, or nil when there is nothing. The field closes.
    func take(for agent: AgentSessionKey) -> (remark: AgentRemark, answering: String?)? {
        let draft = draft(for: agent), remark = AgentRemark(draft.words, line: draft.line)
        guard !remark.words.isEmpty, AgentRemark.excess(draft.words) == 0 else { return nil }
        (drafts[agent], last) = (nil, nil)
        stopWriting()
        return (remark, draft.answering)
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
