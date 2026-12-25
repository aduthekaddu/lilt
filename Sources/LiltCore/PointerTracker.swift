import Foundation

/// Turns the host view's tracking-area callbacks into island events, with a `HoverIntent`
/// deciding rests.
///
/// AppKit replaces the tracking area whenever the island's rectangle changes, and it promises
/// no exit when an area is removed or shrinks away from a still pointer, nor any order between
/// the old area's events and the new one's. So each area gets an id, events from a replaced
/// area are ignored, and after every replacement the host reports where the pointer really
/// is (`reconcile`). Reconciling never counts as movement: an island that grows under a still
/// pointer still never opens on its own.
public struct PointerTracker: Equatable, Sendable {
    public private(set) var intent: HoverIntent
    /// The current tracking area's id.
    public private(set) var area: UInt64 = 0
    /// When the pointer was last measured directly. Enter, exit and movement callbacks queued
    /// before then describe states the measurement already superseded, so they are dropped.
    public private(set) var reconciledAt: TimeInterval = -.infinity

    public init(restDuration: TimeInterval) {
        intent = HoverIntent(restDuration: restDuration)
    }

    public var deadline: TimeInterval? { intent.deadline }

    public mutating func setRestDuration(_ duration: TimeInterval) {
        intent.restDuration = duration
    }

    /// Call when installing a new tracking area; tag the area with the returned id.
    public mutating func newArea() -> UInt64 {
        area &+= 1
        return area
    }

    /// Brings the intent and the reducer in line with where the pointer actually is.
    /// `reducer` is the model's current pointer; returns the event that corrects it, if any.
    public mutating func reconcile(pointerInside: Bool, x: Double, y: Double, at time: TimeInterval,
                                   reducer: Pointer) -> IslandEvent? {
        reconciledAt = max(reconciledAt, time)
        if pointerInside {
            if !intent.isTracking { intent.enter(x: x, y: y, at: time) }
            return reducer == .outside ? .pointerEntered : nil
        }
        if intent.isTracking { intent.exit() }
        return reducer == .inside ? .pointerExited : nil
    }

    // Enter, exit and movement callbacks stamped before the last reconciliation were queued
    // before it measured the pointer, so they are dropped rather than undo it.
    public mutating func entered(area id: UInt64, x: Double, y: Double, at time: TimeInterval) -> IslandEvent? {
        guard id == area, time >= reconciledAt else { return nil }
        // A rebuilt area re-sends "entered" while the pointer never left; restarting the
        // intent then would lose the movement seen so far.
        if !intent.isTracking { intent.enter(x: x, y: y, at: time) }
        return .pointerEntered
    }

    public mutating func exited(area id: UInt64, at time: TimeInterval) -> IslandEvent? {
        guard id == area, time >= reconciledAt else { return nil }
        intent.exit()
        return .pointerExited
    }

    public mutating func moved(x: Double, y: Double, at time: TimeInterval) -> IslandEvent? {
        guard time >= reconciledAt else { return nil }
        return intent.move(x: x, y: y, at: time) ? .pointerRested : nil
    }

    public mutating func check(at time: TimeInterval) -> IslandEvent? {
        intent.check(at: time) ? .pointerRested : nil
    }

    /// Call instead of sending on a `.pointerRested` the island must not act on.
    public mutating func withdrawRest() {
        intent.withdrawRest()
    }
}
