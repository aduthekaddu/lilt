import AppKit
import LiltCore
import Observation
import SwiftUI

/// Observable host around `CompanionEngine`. Schedules only a single one-shot reset timer while
/// a short-lived reaction (poke, dizzy, celebrate) is active; zero background work at rest.
@MainActor @Observable
final class CompanionModel {
    private(set) var engine = CompanionEngine()
    var skin: CompanionSkin = .obsidian
    var tracksPointer = true
    var hapticsEnabled = true
    @ObservationIgnored private var resetTimer: DispatchWorkItem?
    @ObservationIgnored var onSound: ((SoundCue) -> Void)?

    var mood: CompanionMood { engine.currentMood }
    var gaze: CompanionGaze { engine.gaze }

    func poke() {
        apply(.poked)
    }

    func updateContext(_ context: CompanionContext) {
        guard context != engine.context else { return }
        apply(.contextChanged(context))
    }

    func setGaze(_ gaze: CompanionGaze) {
        guard tracksPointer else {
            if engine.gaze != .center { apply(.pointerLeft) }
            return
        }
        guard gaze != engine.gaze else { return }
        apply(.gazeChanged(gaze))
    }

    func pointerLeft() {
        guard engine.gaze != .center else { return }
        apply(.pointerLeft)
    }

    func agentFinished() {
        apply(.agentFinished)
    }

    func agentFailed() {
        apply(.agentFailed)
    }

    func fileDropped() {
        apply(.fileDropped)
    }

    private func apply(_ event: CompanionEvent) {
        let effects = engine.reduce(event, now: Date())
        for effect in effects {
            switch effect {
            case .sound(let cue):
                onSound?(cue)
            case .haptic(let kind):
                guard hapticsEnabled else { continue }
                let pattern: NSHapticFeedbackManager.FeedbackPattern = switch kind {
                case .deny, .alert, .voicedAlert: .generic
                case .poke, .collapse, .levelEdge: .levelChange
                default: .alignment
                }
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            case .scheduleReset(let delay):
                resetTimer?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.apply(.tick) }
                }
                resetTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }
}

private struct CompanionModelKey: EnvironmentKey {
    static let defaultValue: CompanionModel? = nil
}

extension EnvironmentValues {
    var companion: CompanionModel? {
        get { self[CompanionModelKey.self] }
        set { self[CompanionModelKey.self] = newValue }
    }
}
