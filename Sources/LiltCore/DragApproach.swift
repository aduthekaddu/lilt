import CoreGraphics
import Foundation

/// Whether a drag is near the island's open drop zone. It turns near within `nearDistance`
/// and only turns away again beyond `awayDistance`, so a pointer on the edge does not flicker.
public struct DragApproach: Equatable, Sendable {
    public static let nearDistance = 140.0
    public static let awayDistance = 200.0

    public enum Change: Equatable, Sendable {
        case approached, left
    }

    public private(set) var isNear = false

    public init() {}

    /// Updates with the pointer and the drop zone, both in screen coordinates.
    public mutating func update(pointer: CGPoint, zone: CGRect) -> Change? {
        let distance = Self.distance(from: pointer, to: zone)
        if !isNear, distance <= Self.nearDistance {
            isNear = true
            return .approached
        }
        if isNear, distance > Self.awayDistance {
            isNear = false
            return .left
        }
        return nil
    }

    /// Straight-line distance to the nearest point of `rect`; 0 inside it.
    public static func distance(from point: CGPoint, to rect: CGRect) -> Double {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return Double((dx * dx + dy * dy).squareRoot())
    }
}

extension IslandLayout {
    /// The open drop zone's rectangle in screen coordinates (origin bottom-left), for an island
    /// centred on `centerX` and hanging from `top`. Includes the flare at the top corners.
    public func dropZoneFrame(centerX: Double, top: Double) -> CGRect {
        let geometry = geometry(for: .expanded(page: .dropZone, activity: nil))
        let width = geometry.width + 2 * geometry.topRadius
        return CGRect(x: centerX - width / 2, y: top - geometry.height, width: width, height: geometry.height)
    }
}

/// Where a floating panel goes: centred on a point, then moved fully inside `bounds`
/// (inset by `inset`, or by as much as the panel leaves room for). A panel larger than the bounds is
/// aligned to their top-left.
public enum FloatingPlacement {
    public static func frame(size: CGSize, centeredOn point: CGPoint, within bounds: CGRect, inset: Double = 8) -> CGRect {
        let area = bounds.insetBy(dx: min(inset, max(0, bounds.width - size.width) / 2), dy: min(inset, max(0, bounds.height - size.height) / 2))
        var x = point.x - size.width / 2
        var y = point.y - size.height / 2
        x = max(area.minX, min(x, area.maxX - size.width))
        y = min(area.maxY - size.height, max(y, area.minY))
        if size.width > area.width { x = area.minX }
        if size.height > area.height { y = area.maxY - size.height }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
