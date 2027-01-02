import Foundation
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Soundscape player")
struct SoundscapePlayerTests {
    /// Stands in for the Mac's audio: engines that make no sound, or none at all while `hasOutput` is false.
    private final class Speakers: @unchecked Sendable {
        final class Engine: SoundscapeEngine {
            let mixer: SoundscapePlayer.Mixer
            let broke: @Sendable () -> Void
            private(set) var isRunning = true
            init(mixer: SoundscapePlayer.Mixer, broke: @escaping @Sendable () -> Void) { (self.mixer, self.broke) = (mixer, broke) }
            func stop() { isRunning = false }
            func fallAsleep() { isRunning = false }
        }

        private let lock = NSLock()
        private var made: [Engine] = [], output = true, asked = 0
        var engines: [Engine] { lock.withLock { made } }
        var tries: Int { lock.withLock { asked } }
        var hasOutput: Bool {
            get { lock.withLock { output } }
            set { lock.withLock { output = newValue } }
        }

        func open(_ mixer: SoundscapePlayer.Mixer, broke: @escaping @Sendable () -> Void) -> (any SoundscapeEngine)? {
            lock.withLock {
                asked += 1
                guard output else { return nil }
                made.append(Engine(mixer: mixer, broke: broke))
                return made.last
            }
        }
    }

    private let speakers = Speakers()
    private let player: SoundscapePlayer

    init() {
        player = SoundscapePlayer { [speakers] in speakers.open($0, broke: $1) }
        player.soundscape = .rain
    }

    private var wanted: FocusSoundscape? { speakers.engines.last?.mixer.withLock(\.wanted) }

    @Test func anEngineRunsOnlyForAFocusBlock() async {
        #expect(speakers.tries == 0)
        player.isFocusing = true
        #expect(await until { wanted == .rain })
        player.volume = 0.8
        #expect(await until { speakers.engines.last?.mixer.withLock(\.volume) == 0.8 })
        player.soundscape = .warmPad
        #expect(await until { wanted == .warmPad })
        player.isFocusing = false
        #expect(await until { wanted == .off })
        #expect(speakers.engines.last?.isRunning == true, "It fades out first.")
        // The fake never plays a sample, as a device that hangs: the engine is let go of all the same.
        #expect(await until { speakers.engines.last?.isRunning == false })
        #expect(speakers.engines.count == 1)
    }

    /// The headphones go and the Mac has no output for a moment. The soundscape is there again with the next one.
    @Test func itPlaysAgainOnceThereIsAnOutput() async {
        player.isFocusing = true
        #expect(await until { wanted == .rain })
        speakers.hasOutput = false
        speakers.engines[0].broke()
        #expect(await until { speakers.tries == 3 })
        #expect(!speakers.engines[0].isRunning)
        speakers.hasOutput = true
        #expect(await until { speakers.engines.count == 2 && wanted == .rain })
        // The first engine has nothing to say about the second.
        speakers.engines[0].broke()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(speakers.engines.count == 2 && speakers.engines[1].isRunning)
    }

    @Test func anEngineThatStoppedInASleepIsReplacedAfterIt() async {
        player.isFocusing = true
        #expect(await until { wanted == .rain })
        player.lookAgain()
        speakers.engines[0].fallAsleep()
        player.lookAgain()
        #expect(await until { speakers.engines.count == 2 && wanted == .rain })
    }

    @Test func settingsLetItBeHeardForAMoment() async {
        player.preview()
        #expect(await until { wanted == .rain })
        #expect(await until(looks: 500) { wanted == .off })
        #expect(speakers.engines.count == 1)
    }

    @Test func choosingASoundscapeLetsItBeHeard() {
        let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
        var heard = 0
        let page = ActivitySettings(preferences: preferences, hudReplacement: SystemHUDReplacement(), hear: { heard += 1 })
        page.soundscape.wrappedValue = "rain"
        #expect(preferences.focusSoundscape == .rain && heard == 1)
        page.soundscape.wrappedValue = "off"
        #expect(preferences.focusSoundscape == .off && heard == 1)
        // A name from a newer Lilt plays nothing, and choosing Off replaces it.
        preferences.focusSoundscapeName = "whales"
        #expect(page.soundscape.wrappedValue == "off")
        page.soundscape.wrappedValue = "off"
        #expect(preferences.focusSoundscapeName == "off" && heard == 1)
    }
}
