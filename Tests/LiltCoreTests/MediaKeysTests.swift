import Testing
@testable import LiltCore

@Suite("Media keys")
struct MediaKeysTests {
    private func data1(_ code: Int, state: Int, repeating: Bool = false) -> Int {
        code << 16 | state << 8 | (repeating ? 1 : 0)
    }

    @Test func decodesVolumeAndBrightnessKeys() {
        let codes: [(Int, MediaKey)] = [(0, .soundUp), (1, .soundDown), (7, .mute), (2, .brightnessUp), (3, .brightnessDown)]
        for (code, key) in codes {
            #expect(MediaKeyPress(subtype: 8, data1: data1(code, state: 0xA)) == MediaKeyPress(key: key, isDown: true))
            #expect(MediaKeyPress(subtype: 8, data1: data1(code, state: 0xB)) == MediaKeyPress(key: key, isDown: false))
        }
    }

    @Test func aHeldKeyRepeatsAsKeyDowns() {
        let press = MediaKeyPress(subtype: 8, data1: data1(0, state: 0xA, repeating: true))
        #expect(press == MediaKeyPress(key: .soundUp, isDown: true, isRepeat: true))
    }

    @Test func aTakenPressIsTakenWhole() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(MediaKeyPress(key: .soundUp, isDown: true), canTake: true) == .apply)
        // Held: repeats keep changing the level, even if Lilt could no longer start a press.
        #expect(claims.decide(MediaKeyPress(key: .soundUp, isDown: true, isRepeat: true), canTake: false) == .apply)
        #expect(claims.decide(MediaKeyPress(key: .soundUp, isDown: false), canTake: false) == .consume)
        // The press is over; a stray key up now belongs to the system.
        #expect(claims.decide(MediaKeyPress(key: .soundUp, isDown: false), canTake: true) == .pass)
    }

    @Test func aPassedPressIsPassedWhole() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(MediaKeyPress(key: .brightnessDown, isDown: true), canTake: false) == .pass)
        #expect(claims.decide(MediaKeyPress(key: .brightnessDown, isDown: true, isRepeat: true), canTake: true) == .pass)
        #expect(claims.decide(MediaKeyPress(key: .brightnessDown, isDown: false), canTake: true) == .pass)
    }

    @Test func pressesOfDifferentKeysAreIndependent() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(MediaKeyPress(key: .soundUp, isDown: true), canTake: true) == .apply)
        #expect(claims.decide(MediaKeyPress(key: .mute, isDown: true), canTake: false) == .pass)
        #expect(claims.decide(MediaKeyPress(key: .mute, isDown: false), canTake: true) == .pass)
        #expect(claims.decide(MediaKeyPress(key: .soundUp, isDown: false), canTake: false) == .consume)
    }

    @Test func hudShowsOnlyWhereVisible() {
        var model = IslandModel(behavior: IslandBehavior(hudsInFullscreen: true))
        #expect(model.showsHUD)
        _ = model.reduce(.command(.expand), now: .now)
        #expect(!model.showsHUD)
        _ = model.reduce(.command(.collapse), now: .now)
        _ = model.reduce(.suppress(.fullscreen, true), now: .now)
        #expect(model.showsHUD)
        _ = model.reduce(.setBehavior(IslandBehavior(hudsInFullscreen: false)), now: .now)
        #expect(!model.showsHUD)
        _ = model.reduce(.suppress(.fullscreen, false), now: .now)
        _ = model.reduce(.suppress(.userHidden, true), now: .now)
        #expect(!model.showsHUD)
    }

    @Test func leavesOtherEventsAlone() {
        // Keyboard illumination up, down and toggle; play, next, previous.
        for code in [21, 22, 23, 16, 17, 18, 19, 20] {
            #expect(MediaKeyPress(subtype: 8, data1: data1(code, state: 0xA)) == nil)
        }
        // Other system-defined subtypes (e.g. 7, mouse buttons) and unknown key states.
        #expect(MediaKeyPress(subtype: 7, data1: data1(0, state: 0xA)) == nil)
        #expect(MediaKeyPress(subtype: 8, data1: data1(0, state: 0x5)) == nil)
    }

    @Test func coarseAndFineSteps() {
        #expect(LevelStep.steps(shift: false, option: false) == 16)
        #expect(LevelStep.steps(shift: true, option: false) == 16)
        #expect(LevelStep.steps(shift: false, option: true) == 16)
        #expect(LevelStep.steps(shift: true, option: true) == 64)
        #expect(LevelStep.next(from: 0.5, .up, steps: 16) == 9.0 / 16)
        #expect(LevelStep.next(from: 0.5, .down, steps: 16) == 7.0 / 16)
        #expect(LevelStep.next(from: 0.5, .up, steps: 64) == 33.0 / 64)
        #expect(LevelStep.next(from: 0.5, .down, steps: 64) == 31.0 / 64)
    }

    @Test func optionAloneStaysTheSystemsShortcut() {
        #expect(LevelStep.isSystemShortcut(shift: false, option: true))
        #expect(!LevelStep.isSystemShortcut(shift: true, option: true))
        #expect(!LevelStep.isSystemShortcut(shift: true, option: false))
        #expect(!LevelStep.isSystemShortcut(shift: false, option: false))
    }

    @Test func offStepValuesLandOnABoundary() {
        #expect(LevelStep.next(from: 0.30, .up, steps: 16) == 5.0 / 16)
        #expect(LevelStep.next(from: 0.30, .down, steps: 16) == 4.0 / 16)
        #expect(LevelStep.next(from: 0.01, .down, steps: 16) == 0)
        #expect(LevelStep.next(from: 0.99, .up, steps: 16) == 1)
        // A Float read back from the device sits a hair off the boundary it was set to.
        #expect(LevelStep.next(from: Double(Float(5.0 / 16)) + 1e-7, .up, steps: 16) == 6.0 / 16)
        #expect(LevelStep.next(from: 5.0 / 16 - 1e-7, .down, steps: 16) == 4.0 / 16)
    }

    @Test func stepsClampToTheRange() {
        #expect(LevelStep.next(from: 1, .up, steps: 16) == 1)
        #expect(LevelStep.next(from: 0, .down, steps: 64) == 0)
        #expect(LevelStep.next(from: 1.4, .down, steps: 16) == 15.0 / 16)
        #expect(LevelStep.next(from: -0.2, .up, steps: 16) == 1.0 / 16)
    }

    @Test func sixteenPressesCrossTheWholeRange() {
        var level = 0.0
        for _ in 0..<16 { level = LevelStep.next(from: level, .up, steps: 16) }
        #expect(level == 1)
        for _ in 0..<16 { level = LevelStep.next(from: level, .down, steps: 16) }
        #expect(level == 0)
    }

    @Test func muteTogglesAndKeepsTheLevel() {
        #expect(LevelChange.press(.mute, level: 0.4, isMuted: false, steps: 16) == LevelChange(level: 0.4, isMuted: true))
        #expect(LevelChange.press(.mute, level: 0.4, isMuted: true, steps: 16) == LevelChange(level: 0.4, isMuted: false))
    }

    @Test func steppingUnmutes() {
        #expect(LevelChange.press(.soundUp, level: 0.5, isMuted: true, steps: 16) == LevelChange(level: 9.0 / 16, isMuted: false))
        #expect(LevelChange.press(.soundDown, level: 0.5, isMuted: true, steps: 16) == LevelChange(level: 7.0 / 16, isMuted: false))
    }

    @Test func pressingAgainstTheLimitStretches() {
        #expect(LevelChange.press(.soundUp, level: 1, isMuted: false, steps: 16) == LevelChange(level: 1, isMuted: false, stretch: .up))
        #expect(LevelChange.press(.brightnessDown, level: 0, isMuted: false, steps: 64) == LevelChange(level: 0, isMuted: false, stretch: .down))
        // Away from the limit, or reaching it, is a change.
        #expect(LevelChange.press(.soundUp, level: 0, isMuted: false, steps: 16).stretch == nil)
        #expect(LevelChange.press(.soundUp, level: 15.0 / 16, isMuted: false, steps: 16) == LevelChange(level: 1, isMuted: false))
        #expect(LevelChange.press(.mute, level: 1, isMuted: false, steps: 16).stretch == nil)
    }

    @Test func mutedPressAtLimitUnmutes() {
        #expect(LevelChange.press(.soundUp, level: 1, isMuted: true, steps: 16) == LevelChange(level: 1, isMuted: false))
    }

    @Test func stretchPointsTheWayPressed() {
        #expect(HUDStretch(direction: .up, serial: 1).offset == HUDStretch.distance)
        #expect(HUDStretch(direction: .down, serial: 1).offset == -HUDStretch.distance)
        #expect(HUDStretch.distance == 6)
        #expect(MotionSystem().stretchReturn == MotionSystem().spring(.micro))
    }

    @Test func aRepeatedStretchIsANewHUDState() {
        let first = HUDState(kind: .volume, level: 1, stretch: HUDStretch(direction: .up, serial: 1))
        let second = HUDState(kind: .volume, level: 1, stretch: HUDStretch(direction: .up, serial: 2))
        #expect(first != second)
    }

    @Test func observedBrightnessNeedsInput() {
        #expect(ObservedBrightness.showsHUD(secondsSinceInput: 0))
        #expect(ObservedBrightness.showsHUD(secondsSinceInput: 0.4))
        #expect(ObservedBrightness.showsHUD(secondsSinceInput: 1))
        // Auto-brightness, dimming before sleep and the ramp after unlock come with no input.
        #expect(!ObservedBrightness.showsHUD(secondsSinceInput: 1.2))
        #expect(!ObservedBrightness.showsHUD(secondsSinceInput: 300))
        #expect(!ObservedBrightness.showsHUD(secondsSinceInput: -1))
    }
}
