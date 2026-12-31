import Foundation

/// Whether turns can be heard, as the user set it.
public struct AgentTuneRules: Equatable, Sendable {
    /// Lilt's sounds are on.
    public var isOn: Bool
    /// The last bars of a turn sound when it ends, in place of the chime.
    public var playsWhenDone: Bool

    public init(isOn: Bool = true, playsWhenDone: Bool = false) { (self.isOn, self.playsWhenDone) = (isOn, playsWhenDone) }
}

/// The tune of a turn that plays now.
public struct AgentPlayback: Equatable, Sendable {
    /// Tells it from the one before, whose end may be reported late.
    public let id: Int
    public let agent: AgentSessionKey
    public let tune: AgentTune
    /// When its first note sounds. Nil for the moment it takes to make the sound.
    public var startedAt: Date?

    public init(id: Int, agent: AgentSessionKey, tune: AgentTune, startedAt: Date? = nil) {
        (self.id, self.agent, self.tune, self.startedAt) = (id, agent, tune, startedAt)
    }

    /// "38m 12s of work in 14 seconds"
    public func words(for turn: TimeInterval) -> String {
        let sound = Int(tune.home.rounded())
        guard turn > tune.home else { return tune.bars.count == 1 ? "One call" : "\(tune.bars.count) calls" }
        return "\(AgentLedger.length(turn)) of work in \(sound) seconds"
    }

    /// Seconds into the tune, less than 0 before its first note.
    public func time(at date: Date) -> TimeInterval { startedAt.map(date.timeIntervalSince) ?? -1 }
}

extension AgentSession {
    /// How the turn ended, once it has, if it did anything that can be heard.
    public var ending: AgentRun.Ending? {
        guard turnEndedAt != nil, requests.isEmpty, !run.beats.isEmpty else { return nil }
        return switch state {
        case .finished: .done
        case .failed: .failed
        case .ready: .stopped
        case .thinking, .working, .waiting, .calling: nil
        }
    }
}
