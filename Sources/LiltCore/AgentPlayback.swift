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
    /// The user pressed play and listens. Otherwise it stands in for the chime, and is as quiet.
    public let isAsked: Bool
    /// When its first note sounds. Nil for the moment it takes to make the sound.
    public var startedAt: Date?

    public init(id: Int, agent: AgentSessionKey, tune: AgentTune, isAsked: Bool = true, startedAt: Date? = nil) {
        (self.id, self.agent, self.tune, self.isAsked, self.startedAt) = (id, agent, tune, isAsked, startedAt)
    }

    /// The footer compares the work with the whole tune or counts every call in a shorter turn.
    public func words(for turn: TimeInterval, calls: Int) -> String {
        let sound = Int(tune.length.rounded())
        guard turn > tune.length else { return calls == 1 ? "One call" : "\(calls) calls" }
        return "\(AgentLedger.length(turn)) of work in \(sound) seconds"
    }

    /// A note lights up on its scheduled date even when subtracting the start rounds down.
    public func time(at date: Date) -> TimeInterval {
        guard let startedAt else { return -1 }
        let elapsed = date.timeIntervalSince(startedAt)
        if date == startedAt + tune.home { return tune.home }
        if let next = tune.bars.first(where: { $0.start > elapsed }), date == startedAt + next.start { return next.start }
        return elapsed
    }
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

extension AgentLedger {
    /// The user wants to hear the last turn of this session.
    mutating func playTurn(of key: AgentSessionKey, _ effects: inout [AgentLedgerEffect]) {
        guard playback == nil, board?.showing(key).tuneAction != nil, let session = sessions.first(where: { $0.key == key }), let ending = session.ending,
              let tune = AgentTune(session.run, ending: ending) else { return }
        focus = key
        begin(tune, of: key, isAsked: true, &effects)
    }

    /// The session in front stays there for as long as its tune plays, unless one needs the user.
    var isListening: Bool { tunes.isOn && playback != nil && playback?.agent == focus && !sessions.contains(where: \.phase.needsUser) }

    mutating func stopTune(_ effects: inout [AgentLedgerEffect]) {
        playback = nil
        effects.append(.hush)
    }

    /// The last bars of a turn in place of the chime, when the user wants that and nothing else goes on.
    mutating func playEnding(of key: AgentSessionKey, _ effects: inout [AgentLedgerEffect]) {
        guard tunes.isOn, tunes.playsWhenDone, playback == nil, focus == key || !isPicked, !sessions.contains(where: { $0.phase.isBusy || $0.phase.needsUser }),
              let session = sessions.first(where: { $0.key == key }), let tune = AgentTune(session.run, ending: .done) else { return }
        effects.removeAll { $0 == .sound(.agentDone) }
        focus = key
        begin(tune.lastBars, of: key, isAsked: false, &effects)
    }

    /// A tune goes on while its session is in front with nothing new to do, and nobody asks the user for anything.
    mutating func keepTune(_ effects: inout [AgentLedgerEffect]) {
        guard let playback else { return }
        guard isListening, sessions.first(where: { $0.key == playback.agent })?.ending != nil else { return stopTune(&effects) }
        // Another agent's chime would be in another key. The island shows that it is done.
        effects.removeAll { $0 == .sound(.agentDone) || $0 == .sound(.agentError) }
    }

    private mutating func begin(_ tune: AgentTune, of key: AgentSessionKey, isAsked: Bool, _ effects: inout [AgentLedgerEffect]) {
        playbacks += 1
        let new = AgentPlayback(id: playbacks, agent: key, tune: tune, isAsked: isAsked)
        playback = new
        effects.append(.play(new))
    }
}

extension AgentBoard {
    /// Plays the last turn of the session in front as a tune, or stops it. Not while an agent waits for the user.
    public var tuneAction: ActivityAction? {
        if playback != nil { return ActivityAction(id: AgentAction.hush(focus).id, title: "Stop the tune", symbol: "stop.fill", role: .normal) }
        guard tunes.isOn, front.ending != nil, !sessions.contains(where: \.phase.needsUser) else { return nil }
        return ActivityAction(id: AgentAction.play(focus).id, title: "Play this turn as a tune", symbol: "play.fill", role: .normal)
    }
}
