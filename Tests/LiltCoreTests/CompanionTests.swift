import Foundation
import Testing
@testable import LiltCore

@Suite("Pip companion engine")
struct CompanionTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func contextPriorityOrderMatchesUrgency() {
        var ctx = CompanionContext()
        #expect(ctx.ambientMood == .calm)
        ctx.isHovering = true
        #expect(ctx.ambientMood == .curious)
        ctx.isLowPowerMode = true
        #expect(ctx.ambientMood == .sleepy)
        ctx.isPlayingMusic = true
        #expect(ctx.ambientMood == .dancing)
        ctx.hasWorkingAgent = true
        #expect(ctx.ambientMood == .working)
        ctx.hasWaitingAgent = true
        #expect(ctx.ambientMood == .waiting)
        ctx.isDraggingFiles = true
        #expect(ctx.ambientMood == .swallowing)
    }

    @Test func rapidPokesEscalateFromPokedToAnnoyedToDizzyAndReset() {
        var engine = CompanionEngine()
        let e1 = engine.reduce(.poked, now: t0)
        #expect(engine.mood(at: t0) == .poked)
        #expect(e1.contains(.sound(.poke)))
        #expect(e1.contains(.haptic(.poke)))

        _ = engine.reduce(.poked, now: t0.addingTimeInterval(0.3))
        #expect(engine.mood(at: t0.addingTimeInterval(0.3)) == .poked)

        _ = engine.reduce(.poked, now: t0.addingTimeInterval(0.6))
        #expect(engine.mood(at: t0.addingTimeInterval(0.6)) == .annoyed)

        _ = engine.reduce(.poked, now: t0.addingTimeInterval(0.9))
        #expect(engine.mood(at: t0.addingTimeInterval(0.9)) == .annoyed)

        let e5 = engine.reduce(.poked, now: t0.addingTimeInterval(1.2))
        #expect(engine.mood(at: t0.addingTimeInterval(1.2)) == .dizzy)
        #expect(e5.contains(.sound(.dizzy)))
        #expect(e5.contains(.haptic(.deny)))

        // After dizzyDuration elapses, tick returns Pip to ambient calm.
        let afterDizzy = t0.addingTimeInterval(1.2 + CompanionEngine.dizzyDuration + 0.01)
        _ = engine.reduce(.tick, now: afterDizzy)
        #expect(engine.currentMood == .calm)
    }

    @Test func slowPokesOutsideWindowNeverEscalate() {
        var engine = CompanionEngine()
        for step in 0..<6 {
            let time = t0.addingTimeInterval(Double(step) * 3.0)
            _ = engine.reduce(.poked, now: time)
            #expect(engine.mood(at: time) == .poked)
        }
    }

    @Test func gazeClampsToUnitCircleAndResetsOnLeave() {
        let far = CompanionGaze.looking(dx: 500, dy: 500, radius: 100)
        #expect(abs(hypot(far.x, far.y) - 1) < 1e-9)
        #expect(far.x > 0 && far.y > 0)

        let nanGaze = CompanionGaze(x: .nan, y: .infinity)
        #expect(nanGaze == .center)

        var engine = CompanionEngine()
        _ = engine.reduce(.gazeChanged(far), now: t0)
        #expect(engine.gaze == far)
        _ = engine.reduce(.pointerLeft, now: t0)
        #expect(engine.gaze == .center)
    }

    @Test func agentCompletionAndFailureTriggerTemporaryReactions() {
        var engine = CompanionEngine()
        _ = engine.reduce(.agentFinished, now: t0)
        #expect(engine.mood(at: t0) == .celebrating)
        #expect(engine.mood(at: t0.addingTimeInterval(CompanionEngine.celebrateDuration + 0.1)) == .calm)

        _ = engine.reduce(.agentFailed, now: t0.addingTimeInterval(5))
        #expect(engine.mood(at: t0.addingTimeInterval(5)) == .startled)
    }
}
