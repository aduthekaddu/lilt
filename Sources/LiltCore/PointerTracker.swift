import Foundation

/// Turns the host view's tracking-area callbacks into island events, with a `HoverIntent`
/// deciding rests.
///
/// AppKit replaces the tracking area whenever the island's rectangle changes, and it promises
/// no exit when an area is removed or shrinks away from a still pointer, nor any order between
/// the old area's events and the new one's. So each area gets an id, events from a replaced
/// area are ignored, and after every replacement the host reports where the pointer really
/// is (`reconcile`). Reconciling by itself never counts as movement: an island that grows under a
/// still pointer still never opens on its own. A callback that finds the pointer on an island it was
/// not on does count, because the island has stayed as it was measured. It can be the only one, when
/// the pointer is thrown against the top of the screen.
///
/// The island and the bubble beside it are two areas that share an id and are replaced together.
/// AppKit gives no order between leaving one and entering the other either, so the tracker knows
/// which part the pointer is on and ignores an exit from the other. A rest is a rest on one part.
public struct PointerTracker: Equatable, Sendable {
    public private(set) var intent: HoverIntent
    /// The current tracking areas' id.
    public private(set) var area: UInt64 = 0
    /// The part the pointer is on, as far as this tracker knows.
    public private(set) var part = Pointer.outside
    /// When the pointer was last measured directly. Enter, exit and movement callbacks queued
    /// before then describe states the measurement already superseded, so they are dropped.
    public private(set) var reconciledAt: TimeInterval = -.infinity
    /// Where the pointer was last seen on the island, also after it left. A window that covers the island and goes
    /// again makes AppKit report an exit and an entry of a pointer that has not moved.
    private var place: Place?

    private struct Place: Equatable, Sendable { var x, y: Double }

    public init(restDuration: TimeInterval) {
        intent = HoverIntent(restDuration: restDuration)
    }

    public var deadline: TimeInterval? { intent.deadline }

    public mutating func setRestDuration(_ duration: TimeInterval) {
        intent.restDuration = duration
    }

    /// See `HoverIntent.topEdge`.
    public mutating func setTopEdge(_ edge: Double?) {
        intent.topEdge = edge
    }

    /// Call when installing new tracking areas; tag each with the returned id.
    public mutating func newArea() -> UInt64 {
        area &+= 1
        return area
    }

    /// Brings the intent and the reducer in line with the part the pointer is actually on.
    /// `reducer` is the model's current pointer; returns the event that corrects it, if any. `moved` when it was a
    /// movement of the pointer that made the host look.
    public mutating func reconcile(on measured: Pointer, x: Double, y: Double, at time: TimeInterval,
                                   reducer: Pointer, moved: Bool = false) -> IslandEvent? {
        reconciledAt = max(reconciledAt, time)
        arrive(on: measured, x: x, y: y, at: time, moved: moved)
        return reducer == measured ? nil : Self.event(for: measured)
    }

    private static func event(for part: Pointer) -> IslandEvent {
        switch part {
        case .outside: .pointerExited
        case .inside: .pointerEntered
        case .onBubble: .pointerEnteredBubble
        case .onLeftBubble: .pointerEnteredLeftBubble
        case .onFoothold(let foothold): .pointerOnFoothold(foothold)
        }
    }

    private mutating func arrive(on part: Pointer, x: Double, y: Double, at time: TimeInterval, moved: Bool) {
        if part == .outside {
            intent.exit()
        } else {
            if !intent.isTracking || (self.part != .outside && self.part != part) {
                intent.enter(x: x, y: y, at: time, moved: moved && place != Place(x: x, y: y))
            }
            place = Place(x: x, y: y)
        }
        self.part = part
    }

    // Enter, exit and movement callbacks stamped before the last reconciliation were queued
    // before it measured the pointer, so they are dropped rather than undo it.
    public mutating func entered(area id: UInt64, on part: Pointer = .inside, x: Double, y: Double,
                                 at time: TimeInterval) -> IslandEvent? {
        guard id == area, time >= reconciledAt else { return nil }
        // A rebuilt area re-sends "entered" while the pointer never left; restarting the
        // intent then would lose the movement seen so far.
        arrive(on: part, x: x, y: y, at: time, moved: true)
        return Self.event(for: part)
    }

    public mutating func exited(area id: UInt64, from part: Pointer = .inside, at time: TimeInterval) -> IslandEvent? {
        guard id == area, time >= reconciledAt, self.part == part || self.part == .outside else { return nil }
        arrive(on: .outside, x: 0, y: 0, at: time, moved: true)
        return .pointerExited
    }

    public mutating func moved(x: Double, y: Double, at time: TimeInterval) -> IslandEvent? {
        guard time >= reconciledAt else { return nil }
        place = Place(x: x, y: y)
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
