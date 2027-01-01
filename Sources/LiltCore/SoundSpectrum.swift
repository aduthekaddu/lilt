import Accelerate
import Foundation

/// How loud the four parts of a sound are, one for each bar: the basses, what is above them, voices, and cymbals.
/// In decibels, where 0 is a tone as loud as a file can hold.
public typealias SoundBands = SIMD4<Float>

extension SoundBands {
    /// Nothing, or less than anyone hears.
    public static let silent = SoundBands(repeating: SoundSpectrum.quietest)
}

/// Splits the last moment of a sound into `SoundBands`. It keeps its memory, so looking at a frame allocates nothing.
public final class SoundSpectrum {
    /// How many samples one look takes: 43 ms at 48 kHz, long enough to tell a bass from the voice above it.
    public static let length = 2048
    /// Below this a band counts as silent.
    public static let quietest: Float = -100
    /// Where the bands meet, in hertz. They are wider the higher they are, as pitches are.
    static let edges: [Double] = [35, 150, 600, 3_000, 14_000]

    private static let log2Length = vDSP_Length(11)
    private let setup: FFTSetup
    private let bins: [Range<Int>]
    private var window = [Float](repeating: 0, count: length)
    private var windowed = [Float](repeating: 0, count: length)
    private var real = [Float](repeating: 0, count: length / 2)
    private var imaginary = [Float](repeating: 0, count: length / 2)
    private var power = [Float](repeating: 0, count: length / 2)
    private let scale: Float

    /// `rate` is how many samples the sound has in a second.
    public init(rate: Double) {
        setup = vDSP_create_fftsetup(Self.log2Length, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(Self.length), Int32(vDSP_HANN_DENORM))
        let width = rate / Double(Self.length)
        // An even level is no sound, and the window spreads it over the first two bins. Every band has one bin at least.
        let marks = Self.edges.enumerated().map { min(Self.length / 2 - 4 + $0, max(2 + $0, Int(($1 / width).rounded()))) }
        bins = zip(marks, marks.dropFirst()).map { $0 ..< $1 }
        // vDSP gives twice the sum, and the window lets half of the sound through on average. Its leaks take half as much again.
        let peak = Float(Self.length) / 2
        scale = 1 / (peak * peak * 1.5)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// `samples` are the last `length` of them, the oldest first.
    public func bands(of samples: UnsafePointer<Float>) -> SoundBands {
        let half = Self.length / 2
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(Self.length))
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                windowed.withUnsafeBufferPointer { windowed in
                    windowed.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2Length, FFTDirection(kFFTDirection_Forward))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
            }
        }
        var bands = SoundBands.silent
        for (index, range) in bins.enumerated() {
            var sum: Float = 0
            power.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + range.lowerBound, 1, &sum, vDSP_Length(range.count)) }
            bands[index] = max(Self.quietest, 10 * log10(max(1e-12, sum * scale)))
        }
        return bands
    }
}
