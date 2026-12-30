import AppKit
import LiltCore

/// Hosts live AI coding agent sessions inside the island by bridging `AgentHookServer`
/// and the pure `AgentLedger` reducer to `ActivityHost`, `SoundEngine`, and `CompanionModel`.
@MainActor
final class AgentSource: ActivitySource, ActionHandling {
    static let source = AgentLedger.source

    private var ledger = AgentLedger()
    private let server: AgentHookServer
    private weak var host: ActivityHost?
    private var sweepTimer: DispatchSourceTimer?

    var onSound: ((SoundCue) -> Void)?
    var onCompanionEvent: ((CompanionEvent) -> Void)?
    var onOpenApp: ((String) -> Void)?

    var hasWaitingSession: Bool { ledger.hasWaitingSession }
    var hasBusySession: Bool { ledger.hasBusySession }

    init(socketPath: String = AgentHookInstaller.socketPath()) {
        server = AgentHookServer(socketPath: socketPath)
    }

    func start(_ host: ActivityHost) {
        self.host = host
        server.onEvent = { [weak self] event, requestID in
            MainActor.assumeIsolated {
                self?.handle(event, approvalRequestID: requestID)
            }
        }
        server.onDisconnect = { [weak self] requestID in
            MainActor.assumeIsolated {
                self?.handleDisconnect(requestID: requestID)
            }
        }
        server.start()
    }

    func stop() {
        cancelSweep()
        let effects = ledger.releaseAll()
        apply(effects)
        server.stop()
        host = nil
    }

    func perform(_ actionID: String, on activityID: ActivityID) {
        let effects = ledger.perform(actionID: actionID, on: activityID, now: Date())
        apply(effects)
    }

    func dismiss(_ activityID: ActivityID) {
        let effects = ledger.dismiss(activityID, now: Date())
        apply(effects)
    }

    private func handle(_ event: AgentHookEvent, approvalRequestID: String?) {
        let effects = ledger.handle(event, approvalRequestID: approvalRequestID, now: Date())
        apply(effects)
    }

    private func handleDisconnect(requestID: String) {
        let effects = ledger.clientDisconnected(requestID: requestID, now: Date())
        apply(effects)
    }

    private func apply(_ effects: [AgentLedgerEffect]) {
        var scheduledSweep: TimeInterval?
        for effect in effects {
            switch effect {
            case .publish(let activity, let alert):
                host?.publish(activity, alert: alert)
            case .end(let id):
                host?.end(id)
            case .replyApproval(let requestID, let decision, let wireFormat, let suggestionsJSON):
                let payload = AgentHookProtocol.encodeDecision(decision, wireFormat: wireFormat, suggestionsJSON: suggestionsJSON)
                server.reply(requestID: requestID, data: payload)
            case .openTerminal(let bundleID):
                onOpenApp?(bundleID)
            case .sound(let cue):
                onSound?(cue)
            case .companion(let event):
                onCompanionEvent?(event)
            case .scheduleSweep(let delay):
                scheduledSweep = delay
            }
        }
        if let delay = scheduledSweep {
            scheduleSweep(after: delay)
        } else if ledger.sessions.isEmpty {
            cancelSweep()
        }
    }

    private func scheduleSweep(after delay: TimeInterval) {
        cancelSweep()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + max(1, delay), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let effects = self.ledger.sweep(now: Date())
                self.apply(effects)
            }
        }
        sweepTimer = timer
        timer.resume()
    }

    private func cancelSweep() {
        sweepTimer?.cancel()
        sweepTimer = nil
    }
}
