import Foundation

/// Turns the loudness of a sound into the heights of the bars, so that they move as the music does: up at once with
/// a beat and down as it fades, tall in a loud passage, low in a quiet one, and at rest in silence.
///
/// Songs differ in how loud they are, and a player has a volume of its own. So each bar goes by the loudest it has
/// heard lately in its own part of the sound, and that memory fades slowly enough for a quiet passage to stay low.
public struct SoundBars: Equatable, Sendable {
    /// From 0, at rest, to 1.
    public private(set) var heights = SIMD4<Float>.zero
    /// The loudest lately, in decibels.
    private var loudest: SoundBands
    /// How loud it is on average, over about a second.
    private var usual: SoundBands

    /// How much quieter than the basses each part of a song usually is. A part that is much quieter than this is not
    /// there at all, and its bar stays low instead of showing the noise in it.
    private static let slope = SoundBands(0, -3, -9, -18)
    /// What a part may lack of that before its bar stays low.
    private static let slack: Float = 14
    /// From the loudest down to where a bar is at rest.
    private static let range: Float = 30
    /// So much louder than usual is as tall as a bar gets.
    private static let beat: Float = 14
    /// Nothing below this is music.
    private static let floor: Float = -62

    public init() {
        loudest = SoundBands(repeating: -42) + Self.slope
        usual = SoundBands.silent
    }

    public var isAtRest: Bool { heights.max() < 0.004 }

    /// One frame, `time` seconds after the last.
    public mutating func step(_ bands: SoundBands, after time: Double) {
        let time = Float(min(0.25, max(0, time)))
        let isSilent = bands.max() < Self.floor
        if !isSilent {
            // Up with the first beat, and down by 1.2 dB a second.
            loudest += pointwiseMax(bands - loudest, .zero) * Self.part(time, of: 0.04)
            loudest -= 1.2 * time
            let whole = (loudest - Self.slope).max()
            loudest = pointwiseMax(loudest, max(whole - Self.slack, -54) + Self.slope)
            // It follows a passage that gets louder sooner than one that fades, so the first beat after a pause stands out once.
            usual = pointwiseMax(usual, bands - Self.beat)
            let fades = Self.part(time, of: 0.7), grows = Self.part(time, of: 0.3)
            usual += (bands - usual) * SoundBands(repeating: fades).replacing(with: grows, where: bands .> usual)
        }
        var wanted = SIMD4<Float>.zero
        if !isSilent {
            let level = (1 + (bands - loudest) / Self.range).clamped(lowerBound: .zero, upperBound: .one)
            // A chord that is held is loud and does not move. What is louder than a moment ago stands out.
            let beat = ((bands - usual) / Self.beat).clamped(lowerBound: SIMD4(repeating: -1), upperBound: .one)
            wanted = (level * level.squareRoot() * (0.62 + 0.55 * beat)).clamped(lowerBound: .zero, upperBound: .one)
        }
        for index in 0..<4 {
            let change = wanted[index] - heights[index]
            heights[index] += change * Self.part(time, of: change > 0 ? 0.022 : 0.12)
        }
        if isSilent, isAtRest { heights = .zero }
    }

    /// How much of the way a value goes in `time` when it covers two thirds of it in `pace`.
    private static func part(_ time: Float, of pace: Float) -> Float { 1 - exp(-time / pace) }
}
