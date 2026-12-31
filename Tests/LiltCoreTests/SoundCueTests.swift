import Foundation
import Testing
@testable import LiltCore

@Suite("Sound synthesizer")
struct SoundCueTests {
    @Test func everyCueProducesAValidClickFreeWAV() {
        for cue in SoundCue.allCases {
            let data = SoundSynthesizer.wavData(for: cue)
            #expect(data.count > 44, "\(cue.rawValue) has PCM frames")
            #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
            #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
            #expect(String(decoding: data[36..<40], as: UTF8.self) == "data")
            let declaredDataSize = data.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
            #expect(Int(declaredDataSize) == data.count - 44)

            // Read 16-bit PCM samples: check non-silent peak and zero-anchored boundaries.
            let sampleCount = (data.count - 44) / 2
            var maxAbs: Int32 = 0
            var first: Int16 = 0
            var last: Int16 = 0
            data.subdata(in: 44..<data.count).withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                first = Int16(littleEndian: samples[0])
                last = Int16(littleEndian: samples[sampleCount - 1])
                for s in samples {
                    maxAbs = max(maxAbs, abs(Int32(Int16(littleEndian: s))))
                }
            }
            #expect(maxAbs > 1000, "\(cue.rawValue) is audible")
            #expect(abs(Int32(first)) < 100, "\(cue.rawValue) starts near zero")
            #expect(abs(Int32(last)) < 250, "\(cue.rawValue) ends near zero")
        }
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
