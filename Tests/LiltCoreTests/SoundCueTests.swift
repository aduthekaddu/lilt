import Foundation
import Testing
@testable import LiltCore

@Suite("Sound synthesizer")
struct SoundCueTests {
    /// The samples of a WAV file the synthesizer made, once its header is checked.
    private static func samples(_ data: Data, _ name: String) -> [Int16] {
        #expect(data.count > 44, "\(name) has PCM frames")
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        #expect(String(decoding: data[36..<40], as: UTF8.self) == "data")
        let declaredDataSize = data.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        #expect(Int(declaredDataSize) == data.count - 44)
        return data.subdata(in: 44..<data.count).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Int16(littleEndian: $0) }
        }
    }

    @Test func everyCueInEveryPaletteIsAValidClickFreeWAV() throws {
        for palette in SoundPalette.allCases {
            for cue in SoundCue.allCases {
                let name = "\(cue.rawValue) in \(palette.title)"
                let samples = Self.samples(SoundSynthesizer.wavData(for: cue, palette: palette), name)
                let first = try #require(samples.first)
                let last = try #require(samples.last)
                let maxAbs = samples.map { abs(Int32($0)) }.max() ?? 0
                #expect(maxAbs > 1000, "\(name) is audible")
                #expect(abs(Int32(first)) < 100, "\(name) starts near zero")
                #expect(abs(Int32(last)) < 250, "\(name) ends near zero")
            }
        }
    }

    @Test func liltIsThePaletteUntilAnotherIsChosen() {
        for cue in SoundCue.allCases {
            #expect(SoundSynthesizer.wavData(for: cue) == SoundSynthesizer.wavData(for: cue, palette: .lilt), "\(cue.rawValue)")
        }
    }

    @Test func everyPaletteSoundsDifferent() {
        for cue in SoundCue.allCases {
            let sounds = Set(SoundPalette.allCases.map { SoundSynthesizer.wavData(for: cue, palette: $0) })
            #expect(sounds.count == SoundPalette.allCases.count, "\(cue.rawValue)")
        }
    }

    /// A palette makes a cue longer or shorter as a whole, so its notes still come in the same order and beat.
    @Test func aPaletteKeepsTheRhythmOfACue() {
        for palette in SoundPalette.allCases {
            for cue in SoundCue.allCases {
                let frames = (SoundSynthesizer.wavData(for: cue, palette: palette).count - 44) / 2
                let lilts = (SoundSynthesizer.wavData(for: cue).count - 44) / 2
                #expect(abs(Double(frames) - Double(lilts) * palette.voice.time) <= 2, "\(cue.rawValue) in \(palette.title)")
            }
        }
    }

    /// The names are stored in the settings and in backups.
    @Test func paletteNamesStayTheSame() {
        #expect(SoundPalette.allCases.map(\.rawValue) == ["lilt", "glass", "woodblock", "softSynth", "crispClick"])
        #expect(Set(SoundPalette.allCases.map(\.title)).count == SoundPalette.allCases.count)
    }

    @Test func chromeAndAlertCuesArePartitioned() {
        #expect(SoundCue.open.isChrome)
        #expect(SoundCue.pageTurn.isChrome)
        #expect(SoundCue.poke.isChrome)
        #expect(!SoundCue.approval.isChrome)
        #expect(!SoundCue.agentDone.isChrome)
        #expect(!SoundCue.timerDone.isChrome)
    }
}
