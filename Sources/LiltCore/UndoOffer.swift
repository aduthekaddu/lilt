import Foundation

/// What the user took away last, held for a few seconds so that one wrong click loses nothing.
/// The shelf and the timers share this rule: one offer at a time, taken back once or not at all.
/// It is held in memory only: what was removed is already gone from what is saved.
public struct UndoOffer<Removed: Sendable>: Sendable {
    /// How long an offer lasts, in seconds on screen.
    public let duration: TimeInterval = 6

    /// What Undo would bring back now.
    public internal(set) var removed: Removed?
    /// The latest offer's number. A deadline that names an older one ends nothing.
    public private(set) var number = 0

    public init() {}

    /// Offers `removed` in place of anything offered before.
    public mutating func offer(_ removed: Removed) {
        self.removed = removed
        number += 1
    }

    /// Undo, or the offer is over for another reason: returns what was offered and offers nothing.
    public mutating func take() -> Removed? {
        defer { removed = nil }
        return removed
    }

    /// The time of offer `number` is up. Returns what is gone for good.
    public mutating func expire(_ number: Int) -> Removed? {
        number == self.number ? take() : nil
    }
}
