import Foundation
import Testing
@testable import LiltCore

@Suite("Focus soundscapes")
struct FocusSoundscapeTests {
    private static let rate = 44_100.0
    private static let sounds = FocusSoundscape.allCases.filter { $0 != .off }

    private static func samples(_ soundscape: FocusSoundscape, seconds: Double = 2, seed: UInt64 = 0x5EED, rate: Double = rate) -> [Float] {
        var generator = SoundscapeGenerator(soundscape, sampleRate: rate, seed: seed)
        return (0..<Int(seconds * rate)).map { _ in generator.next() }
    }

    private static func rms(_ samples: some Collection<Float>) -> Double {
        (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    private static func ears(of mixer: inout SoundscapeMixer, seconds: Double) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: Int(seconds * mixer.sampleRate)), right = left
        left.withUnsafeMutableBufferPointer { left in right.withUnsafeMutableBufferPointer { mixer.fill(left: left, right: $0) } }
        return (left, right)
    }

    /// How often the sound crosses zero in a second: more for a brighter sound.
    private static func crossings(_ samples: [Float], seconds: Double = 2) -> Double {
        Double(zip(samples, samples.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count) / seconds
    }

    /// Near 3 for noise that is even; far more for one with sudden loud moments.
    private static func kurtosis(_ samples: [Float]) -> Double {
        let mean = samples.reduce(0) { $0 + Double($1) } / Double(samples.count)
        let variance = samples.reduce(0) { $0 + pow(Double($1) - mean, 2) } / Double(samples.count)
        return samples.reduce(0) { $0 + pow(Double($1) - mean, 4) } / Double(samples.count) / (variance * variance)
    }

    @Test func everySoundscapeIsQuietEvenAndInRange() {
        for soundscape in Self.sounds {
            let samples = Self.samples(soundscape)
            #expect(samples.allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(soundscape)")
            let level = Self.rms(samples)
            #expect((0.05...0.2).contains(level), "\(soundscape) is at \(level)")
            let mean = samples.reduce(0) { $0 + Double($1) } / Double(samples.count)
            #expect(abs(mean) < 0.05, "\(soundscape) leans to one side by \(mean)")
        }
        #expect(Self.samples(.off, seconds: 0.1).allSatisfy { $0 == 0 })
    }

    /// A drop of rain that is cut off at full scale is a crackle, and the loudest moment is long in coming.
    @Test func nothingIsCutOffAtFullScale() {
        for soundscape in Self.sounds {
            let loudest = Self.samples(soundscape, seconds: 30).reduce(0) { max($0, abs($1)) }
            #expect(loudest < 0.7, "\(soundscape) goes up to \(loudest)")
        }
    }

    /// The same sound in both ears is in the middle of the head. In two of its own it is all around.
    @Test func eachEarHearsItsOwn() {
        for soundscape in Self.sounds {
            var mixer = SoundscapeMixer(sampleRate: Self.rate)
            (mixer.wanted, mixer.volume) = (soundscape, 1)
            _ = Self.ears(of: &mixer, seconds: SoundscapeMixer.fadeSeconds)
            let (left, right) = Self.ears(of: &mixer, seconds: 4)
            #expect((0.05...0.2).contains(Self.rms(left)) && (0.05...0.2).contains(Self.rms(right)), "\(soundscape)")
            let both = zip(left, right).reduce(0) { $0 + Double($1.0) * Double($1.1) } / Double(left.count)
            let alike = both / (Self.rms(left) * Self.rms(right))
            // The pad's tones are the same, as two that differ would cancel each other out in a room. Only their swell differs.
            #expect(soundscape == .warmPad ? (0.5...0.99).contains(alike) : abs(alike) < 0.1, "\(soundscape): \(alike)")
        }
    }

    @Test func eachSoundscapeHasItsOwnCharacter() {
        let brown = Self.crossings(Self.samples(.brownNoise))
        let pink = Self.crossings(Self.samples(.pinkNoise))
        let pad = Self.crossings(Self.samples(.warmPad))
        #expect(brown < pink / 2, "Brown noise is darker than pink: \(brown) and \(pink) crossings a second.")
        #expect(pad < brown / 4, "The pad is a low chord: \(pad) crossings a second.")
        let rain = Self.kurtosis(Self.samples(.rain))
        #expect(rain > 4, "Rain comes in drops: \(rain)")
        #expect(Self.kurtosis(Self.samples(.pinkNoise)) < 3.5)
        #expect(Self.kurtosis(Self.samples(.brownNoise)) < 3.5)
    }

    @Test func theSameSeedGivesTheSameSound() {
        for soundscape in Self.sounds {
            #expect(Self.samples(soundscape, seconds: 0.2) == Self.samples(soundscape, seconds: 0.2), "\(soundscape)")
        }
        for soundscape in Self.sounds {
            #expect(Self.samples(soundscape, seconds: 0.2, seed: 1) != Self.samples(soundscape, seconds: 0.2, seed: 2), "\(soundscape)")
        }
    }

    @Test func itPlaysOnlyWhileAFocusBlockRuns() {
        let later = Date(timeIntervalSince1970: 2_000_000_000)
        let block = TimerContent(label: "Focus", duration: 1500, endsAt: later, focus: FocusSession())
        var paused = block
        paused.phase = .paused(remaining: 600)
        var over = block
        over.phase = .finished
        let rest = TimerContent(label: "Short Break", duration: 300, endsAt: later, focus: FocusSession(kind: .shortBreak))
        let tea = TimerContent(label: "Tea", duration: 180, endsAt: later)

        #expect(FocusSoundscape.plays(during: [block]))
        #expect(FocusSoundscape.plays(during: [tea, block]))
        #expect(!FocusSoundscape.plays(during: []))
        #expect(!FocusSoundscape.plays(during: [paused]))
        #expect(!FocusSoundscape.plays(during: [over]))
        #expect(!FocusSoundscape.plays(during: [rest]))
        #expect(!FocusSoundscape.plays(during: [tea]))
    }

    @Test func theLedgerKnowsWhenAFocusBlockRuns() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var ledger = TimerLedger()
        _ = ledger.reduce(.launch(saved: []), now: start)
        #expect(!ledger.isFocusing)
        _ = ledger.reduce(.start(duration: 180, label: "Tea"), now: start)
        #expect(!ledger.isFocusing)

        let block = try #require(ledger.nextID)
        _ = ledger.reduce(.startFocus(FocusSession(focusDuration: 600, shortBreakDuration: 120)), now: start)
        #expect(ledger.isFocusing)
        _ = ledger.reduce(.toggle(block), now: start.addingTimeInterval(60))
        #expect(!ledger.isFocusing, "Paused")
        _ = ledger.reduce(.toggle(block), now: start.addingTimeInterval(90))
        #expect(ledger.isFocusing)

        _ = ledger.reduce(.checkClock, now: start.addingTimeInterval(631))
        #expect(!ledger.isFocusing, "Over")
        _ = ledger.reduce(.advanceFocus(block), now: start.addingTimeInterval(632))
        #expect(!ledger.isFocusing, "A break")
    }

    @Test func theMixerFadesInAndOut() {
        var mixer = SoundscapeMixer(sampleRate: Self.rate)
        #expect(mixer.next() == .zero)

        mixer.wanted = .brownNoise
        let fade = Int(SoundscapeMixer.fadeSeconds * Self.rate)
        var first: [SIMD2<Float>] = []
        for _ in 0..<fade { first.append(mixer.next()) }
        #expect(first.prefix(100).allSatisfy { abs($0.x) < 0.001 && abs($0.y) < 0.001 }, "It starts from silence.")
        #expect(mixer.gain > 0.99 && mixer.gain <= 1)
        _ = mixer.next()
        _ = mixer.next()
        #expect(mixer.gain == 1)
        #expect(mixer.playing == .brownNoise)

        mixer.wanted = .off
        var last: Float = 1
        var steps = 0
        while mixer.gain > 0 {
            _ = mixer.next()
            #expect(mixer.gain < last)
            last = mixer.gain
            steps += 1
            if steps > fade + 10 { break }
        }
        #expect(abs(steps - fade) <= 2, "It fades out in \(steps) samples.")
        #expect(mixer.gain == 0)
        #expect(mixer.next() == .zero)
    }

    @Test func anotherSoundscapeComesInOnlyOnceTheFirstIsGone() {
        var mixer = SoundscapeMixer(sampleRate: Self.rate)
        mixer.wanted = .rain
        for _ in 0..<Int(SoundscapeMixer.fadeSeconds * Self.rate) + 10 { _ = mixer.next() }
        #expect(mixer.playing == .rain && mixer.gain == 1)

        mixer.wanted = .warmPad
        var gain = mixer.gain
        var switched = false
        let step = Float(1 / (SoundscapeMixer.fadeSeconds * Self.rate)) * 1.02
        for _ in 0..<Int(2.2 * SoundscapeMixer.fadeSeconds * Self.rate) {
            let wasPlaying = mixer.playing
            _ = mixer.next()
            #expect(abs(mixer.gain - gain) <= step)
            if mixer.playing != wasPlaying {
                #expect(wasPlaying == .rain && mixer.playing == .warmPad)
                #expect(mixer.gain == 0, "The pad starts from silence.")
                switched = true
            }
            if !switched { #expect(mixer.gain <= gain, "Rain only fades out.") }
            gain = mixer.gain
        }
        #expect(switched)
        #expect(mixer.playing == .warmPad && mixer.gain == 1)
    }

    @Test func theVolumeSetsHowLoudItIs() {
        func level(_ volume: Float) -> Double {
            var mixer = SoundscapeMixer(sampleRate: Self.rate)
            mixer.volume = volume
            mixer.wanted = .pinkNoise
            for _ in 0..<Int(SoundscapeMixer.fadeSeconds * Self.rate) + 10 { _ = mixer.next() }
            return Self.rms(Self.ears(of: &mixer, seconds: 1).left)
        }
        let full = level(1)
        let half = level(0.5)
        #expect(abs(full / half - 2) < 0.02, "\(full) and \(half)")
        #expect(level(0) == 0)
    }

    @Test func aFadeTakesAsLongAtAnotherSampleRate() {
        var mixer = SoundscapeMixer(sampleRate: 48_000)
        mixer.wanted = .warmPad
        let fade = Int(SoundscapeMixer.fadeSeconds * 48_000)
        for _ in 0..<(fade - 10) { _ = mixer.next() }
        #expect(mixer.gain < 1)
        for _ in 0..<20 { _ = mixer.next() }
        #expect(mixer.gain == 1)
    }

    /// The names are stored in the settings and in backups.
    @Test func namesStayTheSame() {
        #expect(FocusSoundscape.allCases.map(\.rawValue) == ["off", "brownNoise", "pinkNoise", "rain", "warmPad"])
        #expect(Set(FocusSoundscape.allCases.map(\.title)).count == FocusSoundscape.allCases.count)
    }
}
