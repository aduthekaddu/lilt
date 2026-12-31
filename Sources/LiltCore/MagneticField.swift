import Foundation

/// Subtle 3D tilt, magnetic pull, and specular spotlight position for an interactive surface
/// responding to a local pointer inside the open island or floating tray.
public struct MagneticResponse: Equatable, Sendable {
    public var pitchDegrees: Double
    public var yawDegrees: Double
    public var offsetX: Double
    public var offsetY: Double
    /// Normalized 0...1 spotlight position along width and height.
    public var spotX: Double
    public var spotY: Double
    /// 0 at rest, 1 while the pointer actively engages the surface.
    public var intensity: Double

    public static let rest = MagneticResponse(
        pitchDegrees: 0, yawDegrees: 0, offsetX: 0, offsetY: 0, spotX: 0.5, spotY: 0.5, intensity: 0
    )

    public init(pitchDegrees: Double, yawDegrees: Double, offsetX: Double, offsetY: Double,
                spotX: Double, spotY: Double, intensity: Double) {
        self.pitchDegrees = pitchDegrees
        self.yawDegrees = yawDegrees
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.spotX = spotX
        self.spotY = spotY
        self.intensity = intensity
    }
}

/// Pure pointer-to-tilt math for tactile cards, artwork, and tiles.
/// Zero timers, zero global monitors: evaluated only from local hover points while open.
public struct MagneticField: Equatable, Sendable {
    public var maxTiltDegrees: Double
    public var maxShift: Double
    public var strength: Double

    public init(maxTiltDegrees: Double = 6.5, maxShift: Double = 3.0, strength: Double = 1.0) {
        self.maxTiltDegrees = max(0, maxTiltDegrees)
        self.maxShift = max(0, maxShift)
        self.strength = max(0, min(2, strength))
    }

    /// Evaluates tilt, pull, and specular coordinates for a point inside a `(width, height)` box
    /// with top-left origin. Returns `.rest` for degenerate sizes or non-finite inputs.
    public func response(x: Double, y: Double, width: Double, height: Double, reduceMotion: Bool = false) -> MagneticResponse {
        guard !reduceMotion,
              width > 0, height > 0,
              x.isFinite, y.isFinite, width.isFinite, height.isFinite else {
            return .rest
        }
        let u = min(1, max(0, x / width))
        let v = min(1, max(0, y / height))
        // Centered coordinates in -1...1.
        let nx = u * 2 - 1
        let ny = v * 2 - 1
        // Soft radial easing keeps edges tactile without feeling abrupt.
        let easedX = nx * (0.75 + 0.25 * abs(nx))
        let easedY = ny * (0.75 + 0.25 * abs(ny))
        let scale = strength
        return MagneticResponse(
            pitchDegrees: clamp(-easedY * maxTiltDegrees * scale, limit: maxTiltDegrees),
            yawDegrees: clamp(easedX * maxTiltDegrees * scale, limit: maxTiltDegrees),
            offsetX: clamp(easedX * maxShift * scale, limit: maxShift),
            offsetY: clamp(easedY * maxShift * scale, limit: maxShift),
            spotX: u,
            spotY: v,
            intensity: min(1, scale)
        )
    }

    private func clamp(_ value: Double, limit: Double) -> Double {
        min(limit, max(-limit, value))
    }
}

/// Computes the header page-button capsule's continuous slot position during a two-finger `PageSwipe`,
/// so the capsule glides with fingers just like `AgentRail` instead of jumping after release.
public enum PageIndicatorTrack {
    public static func slotPosition(pages: [ExpandedPage], current: ExpandedPage, direct: Int,
                                    overflow: Bool, slide: PageSlide?, reduceMotion: Bool = false) -> Double? {
        guard let currentIndex = pages.firstIndex(of: current) else { return nil }
        let slotForIndex: (Int) -> Double = { index in
            if index < direct { return Double(index) }
            return overflow ? Double(direct) : Double(max(0, direct - 1))
        }
        let baseSlot = slotForIndex(currentIndex)
        guard !reduceMotion, let slide, abs(slide.offset) > 1e-6 else { return baseSlot }

        // `-slide.offset` is how many pages right of `current` the center of the island sits.
        let middle = Double(currentIndex) - slide.offset
        let maxPage = Double(max(0, pages.count - 1))
        let lastSlot = Double(overflow ? direct : max(0, direct - 1))

        if middle < 0 {
            return max(-0.22, middle * 0.25)
        }
        if middle > maxPage {
            return lastSlot + min(0.22, (middle - maxPage) * 0.25)
        }
        let low = Int(middle.rounded(.down))
        let high = min(pages.count - 1, low + 1)
        let frac = middle - Double(low)
        let lowSlot = slotForIndex(low)
        let highSlot = slotForIndex(high)
        return lowSlot + (highSlot - lowSlot) * frac
    }
}
