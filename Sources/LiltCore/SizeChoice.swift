import Foundation

/// The sizes a video can be brought to by hand, from the smallest that is still worth a look to the largest that
/// makes sense, and where each of them is on a slider.
///
/// Each step along the slider is the same share of the size, as 2 and 4 MB are as far apart to the eye as 20 and 40.
/// The sizes on it are round, and those that mail and chats take are easy to hit.
public struct SizeChoice: Equatable, Sendable {
    public let facts: MediaFacts
    public let smallest: Int64
    public let largest: Int64

    /// What Discord, Gmail and others stop at.
    static let landmarks: [Int64] = [8, 10, 16, 20, 25, 50, 100].map { $0 * 1_000_000 }
    /// How near on the slider a landmark catches the pointer.
    private static let catching = 0.025
    private static let leastRoom = 1.6
    private static let leastSide = 640
    /// Whatever takes this can take a little more.
    private static let leastWorthIt: Int64 = 200_000

    /// Nil for one with hardly anything to choose.
    public init?(_ facts: MediaFacts) {
        guard facts.hasPicture, facts.duration > 0, let best = MediaPlan.fitting(facts, in: facts.bytes) else { return nil }
        self.facts = facts
        smallest = Self.round(MediaPlan.leastBytes(facts, side: Self.leastSide), .up)
        largest = Self.round(min(best.bytes(for: facts.duration), Double(facts.bytes) * 0.9), .down)
        guard largest >= Self.leastWorthIt, Double(largest) >= Double(smallest) * Self.leastRoom else { return nil }
    }

    /// From 0 for the smallest to 1 for the largest.
    public func position(of bytes: Int64) -> Double {
        min(1, max(0, log(Double(max(1, bytes)) / Double(smallest)) / log(Double(largest) / Double(smallest))))
    }

    public func bytes(at position: Double) -> Int64 {
        let position = min(1, max(0, position))
        let near = Self.landmarks.filter { (smallest...largest).contains($0) }.min { abs(self.position(of: $0) - position) < abs(self.position(of: $1) - position) }
        if let near, abs(self.position(of: near) - position) <= Self.catching { return near }
        return min(largest, max(smallest, Self.round(Double(smallest) * pow(Double(largest) / Double(smallest), position), .toNearestOrEven)))
    }

    /// The size one key press further along the slider, or the same one at its end. Where the sizes are close
    /// together a short way can round back to where it started, so it goes on until there is another one.
    public func step(from bytes: Int64, larger: Bool) -> Int64 {
        let start = position(of: bytes)
        for way in 1...20 {
            let next = self.bytes(at: start + (larger ? 0.05 : -0.05) * Double(way))
            if larger ? next > bytes : next < bytes { return next }
        }
        // A landmark close to the end catches all that is left of the way.
        return larger ? max(bytes, largest) : min(bytes, smallest)
    }

    public func isLandmark(_ bytes: Int64) -> Bool { Self.landmarks.contains(bytes) }

    /// "Up to 1280 × 720", and how many frames when those are few. Where so much moves that it does not fit, it gets less.
    public func words(for bytes: Int64) -> String {
        guard let plan = MediaPlan.fitting(facts, in: bytes) else { return "" }
        let frames = Int(plan.frameRate.rounded())
        return "Up to \(plan.width) × \(plan.height)" + (plan.frameRate < min(24, facts.frameRate) ? ", \(frames) frames a second" : "")
    }

    /// To two digits, as nobody asks for 7.283 MB.
    private static func round(_ bytes: Double, _ rule: FloatingPointRoundingRule) -> Int64 {
        guard bytes >= 10 else { return 10 }
        let unit = pow(10, floor(log10(bytes)) - 1)
        return Int64((bytes / unit).rounded(rule) * unit)
    }
}
