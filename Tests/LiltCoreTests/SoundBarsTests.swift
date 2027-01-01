import Foundation
import Testing
@testable import LiltCore

@Suite("Sound bars")
struct SoundBarsTests {
    private static let rate = 48_000.0

    private func bands(_ sound: (Double) -> Double) -> SoundBands {
        let samples = (0..<SoundSpectrum.length).map { Float(sound(Double($0) / Self.rate)) }
        return samples.withUnsafeBufferPointer { SoundSpectrum(rate: Self.rate).bands(of: $0.baseAddress!) }
    }

    private func tone(_ hertz: Double, _ size: Double = 1) -> (Double) -> Double { { size * sin(2 * .pi * hertz * $0) } }

    /// Frames of 1/30 s.
    private func play(_ bars: inout SoundBars, _ bands: SoundBands, for seconds: Double) {
        for _ in 0..<Int((seconds * 30).rounded()) { bars.step(bands, after: 1 / 30) }
    }

    @Test(arguments: [(80.0, 0), (300, 1), (1_200, 2), (7_000, 3)])
    func aToneIsInItsOwnBand(_ hertz: Double, _ band: Int) {
        let bands = bands(tone(hertz))
        #expect(abs(bands[band]) < 1)
        for other in 0..<4 where other != band { #expect(bands[other] < -25) }
    }

    @Test func aTenthOfTheSizeIsTwentyDecibelsLess() {
        #expect(abs(bands(tone(1_200, 0.1))[2] - bands(tone(1_200))[2] + 20) < 0.1)
    }

    @Test func silenceIsSilentAndAnEvenLevelIsNoSound() {
        #expect(bands { _ in 0 } == .silent)
        #expect(bands { _ in 0.5 }.max() < -40)
    }

    /// A call over old headphones has 8,000 samples a second, and a studio's sound card 192,000.
    @Test(arguments: [8_000, 44_100, 96_000, 192_000] as [Double])
    func everyRateHasItsFourBands(_ rate: Double) {
        let samples = (0..<SoundSpectrum.length).map { Float(sin(2 * .pi * 1_000 * Double($0) / rate)) }
        let bands = samples.withUnsafeBufferPointer { SoundSpectrum(rate: rate).bands(of: $0.baseAddress!) }
        #expect(bands[2] > -3 && bands[2] == bands.max())
    }

    @Test func aBeatIsUpInAFrameAndFadesAfterIt() {
        var bars = SoundBars()
        let pause = SoundBands(-40, -40, -40, -60), beat = SoundBands(-10, -40, -40, -60)
        for _ in 0..<8 {
            bars.step(beat, after: 1 / 30)
            play(&bars, pause, for: 0.5)
        }
        let low = bars.heights[0]
        bars.step(beat, after: 1 / 30)
        let high = bars.heights[0]
        #expect(low < 0.15 && high > 0.6)
        bars.step(pause, after: 1 / 30)
        #expect(bars.heights[0] < high && bars.heights[0] > high / 2)
    }

    @Test func aQuietSongFillsTheBarsAsALoudOneDoes() {
        func height(_ loudness: Float) -> Float {
            var bars = SoundBars(), top: Float = 0
            for step in 0..<300 {
                bars.step(SoundBands(0, -3, -9, -18) + loudness + (step % 15 == 0 ? 0 : -12), after: 1 / 30)
                if step > 200 { top = max(top, bars.heights[0]) }
            }
            return top
        }
        #expect(abs(height(-8) - height(-30)) < 0.1)
    }

    @Test func aQuietPassageAfterALoudOneStaysLow() {
        var bars = SoundBars()
        play(&bars, SoundBands(-10, -13, -19, -28), for: 4)
        let loud = bars.heights.max()
        play(&bars, SoundBands(-34, -37, -43, -52), for: 3)
        #expect(loud > 0.5 && bars.heights.max() < 0.15)
    }

    /// A lone voice has no cymbals. Their bar must not show the hiss below it.
    @Test func aPartThatIsNotThereStaysLow() {
        var bars = SoundBars()
        play(&bars, SoundBands(-75, -18, -24, -72), for: 3)
        #expect(bars.heights[0] < 0.05 && bars.heights[3] < 0.05 && bars.heights[1] > 0.4)
    }

    @Test func inSilenceTheyComeToRestWithinASecond() {
        var bars = SoundBars()
        play(&bars, SoundBands(-10, -13, -19, -28), for: 2)
        #expect(!bars.isAtRest)
        play(&bars, .silent, for: 1)
        #expect(bars.isAtRest && bars.heights == .zero)
    }

    /// A Mac that was busy, or a clock that went back.
    @Test func aLateFrameDoesNotBreakThem() {
        var bars = SoundBars()
        for time in [1 / 30, 40, -3, 0, .nan] as [Double] {
            bars.step(SoundBands(-10, -13, -19, -28), after: time)
            #expect((0..<4).allSatisfy { (0...1).contains(bars.heights[$0]) })
        }
    }
}
