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
