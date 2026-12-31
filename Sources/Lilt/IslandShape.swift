import LiltCore
import SwiftUI

/// The island silhouette, hanging from the top edge of its canvas and centred horizontally.
/// Top corners flare outward (a concave fillet into the screen edge); bottom corners are
/// continuous-curvature rounds. Every dimension animates.
struct IslandShape: Shape {
    var width: Double
    var height: Double
    var topRadius: Double
    var bottomRadius: Double

    init(_ geometry: IslandGeometry) {
        width = geometry.width
        height = geometry.height
        topRadius = geometry.topRadius
        bottomRadius = geometry.bottomRadius
    }

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(width, height), AnimatablePair(topRadius, bottomRadius)) }
        set {
            width = newValue.first.first
            height = newValue.first.second
            topRadius = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    /// Control-point factor for the bottom corners: 0.5523 draws a circle, a little more
    /// gives the softer, continuous look of Apple's hardware corners.
    private static let corner = 0.62

    func path(in rect: CGRect) -> Path {
        let w = max(0, width)
        let h = max(0, height)
        let x0 = rect.midX - w / 2
        let x1 = rect.midX + w / 2
        let top = rect.minY
        let bottom = top + h
        let br = min(max(0, bottomRadius), w / 2, h)
        let tr = min(max(0, topRadius), h - br)
        let k = Self.corner

        var p = Path()
        p.move(to: CGPoint(x: x0 - tr, y: top))
        if tr > 0 {
            p.addCurve(to: CGPoint(x: x0, y: top + tr),
                       control1: CGPoint(x: x0 - tr + tr * k, y: top),
                       control2: CGPoint(x: x0, y: top + tr - tr * k))
        }
        p.addLine(to: CGPoint(x: x0, y: bottom - br))
        p.addCurve(to: CGPoint(x: x0 + br, y: bottom),
                   control1: CGPoint(x: x0, y: bottom - br + br * k),
                   control2: CGPoint(x: x0 + br - br * k, y: bottom))
        p.addLine(to: CGPoint(x: x1 - br, y: bottom))
        p.addCurve(to: CGPoint(x: x1, y: bottom - br),
                   control1: CGPoint(x: x1 - br + br * k, y: bottom),
                   control2: CGPoint(x: x1, y: bottom - br + br * k))
        p.addLine(to: CGPoint(x: x1, y: top + tr))
        if tr > 0 {
            p.addCurve(to: CGPoint(x: x1 + tr, y: top),
                       control1: CGPoint(x: x1, y: top + tr - tr * k),
                       control2: CGPoint(x: x1 + tr - tr * k, y: top))
        }
        p.closeSubpath()
        return p
    }

    /// Whether a point is on the island, in points from its horizontal centre and top edge.
    func reaches(x: Double, y: Double) -> Bool { path(in: .zero).contains(CGPoint(x: x, y: y)) }

    /// Whether the open island reaches a pointer that lies here, also once it has moved by `drift`. The
    /// outline is widest at the top, so the lower corners tell.
    func reaches(_ pointer: Foothold) -> Bool {
        let drift = Foothold.drift
        return reaches(x: pointer.x - drift, y: pointer.y + drift) && reaches(x: pointer.x + drift, y: pointer.y + drift)
    }
}

/// Traces the continuous bottom contour of `IslandShape` from the left lower curve to the right lower curve,
/// inset inward so an ambient progress hairline hugs the notch rim without bleeding past the clip.
struct IslandBottomEdge: Shape {
    var width: Double
    var height: Double
    var bottomRadius: Double
    var inset: Double = 1.0

    init(_ geometry: IslandGeometry, inset: Double = 1.0) {
        width = geometry.width
        height = geometry.height
        bottomRadius = geometry.bottomRadius
        self.inset = inset
    }

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Double> {
        get { AnimatablePair(AnimatablePair(width, height), bottomRadius) }
        set {
            width = newValue.first.first
            height = newValue.first.second
            bottomRadius = newValue.second
        }
    }

    private static let corner = 0.62

    func path(in rect: CGRect) -> Path {
        let w = max(0, width - 2 * inset)
        let h = max(0, height - inset)
        guard w > 2, h > 1 else { return Path() }
        let x0 = rect.midX - w / 2
        let x1 = rect.midX + w / 2
        let bottom = rect.minY + h
        let br = min(max(0, bottomRadius - inset), w / 2, h)
        let k = Self.corner

        var p = Path()
        p.move(to: CGPoint(x: x0, y: bottom - br))
        if br > 0 {
            p.addCurve(to: CGPoint(x: x0 + br, y: bottom),
                       control1: CGPoint(x: x0, y: bottom - br + br * k),
                       control2: CGPoint(x: x0 + br - br * k, y: bottom))
        }
        p.addLine(to: CGPoint(x: x1 - br, y: bottom))
        if br > 0 {
            p.addCurve(to: CGPoint(x: x1, y: bottom - br),
                       control1: CGPoint(x: x1 - br + br * k, y: bottom),
                       control2: CGPoint(x: x1, y: bottom - br + br * k))
        }
        return p
    }
}
