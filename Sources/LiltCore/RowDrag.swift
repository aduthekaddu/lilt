import Foundation

/// A row on its way through a list of rows of one height, held by the pointer.
public struct RowDrag: Equatable, Sendable {
    /// The place it is over now. The other rows make room for it there.
    public private(set) var slot: Int
    /// Its top edge, from the top of the list.
    public private(set) var offset: Double
    private let start: Int
    private let count: Int
    private let rowHeight: Double

    /// How far past the middle of the next place a row goes before it takes it, in rows. A hand that trembles there
    /// would otherwise make two rows swap back and forth.
    private static let slack = 0.08

    public init(row: Int, of count: Int, rowHeight: Double) {
        start = row
        slot = row
        self.count = count
        self.rowHeight = rowHeight
        offset = Double(row) * rowHeight
    }

    /// The pointer is `translation` below where it picked the row up. The row follows it one to one inside the list,
    /// and a little past its ends.
    public mutating func move(by translation: Double) {
        let wanted = Double(start) * rowHeight + translation
        let end = Double(count - 1) * rowHeight
        let inside = min(max(wanted, 0), end)
        offset = inside + copysign(Self.band(abs(wanted - inside), room: rowHeight), wanted - inside)
        let place = inside / rowHeight
        if abs(place - Double(slot)) > 0.5 + Self.slack { slot = Int(place.rounded()) }
    }

    /// Where another row is drawn meanwhile, when the list has it at `row` and the held one at `held`. The others keep their
    /// order and leave the held one its place, also where the list will not have it.
    public func place(of row: Int, held: Int) -> Int {
        let other = row > held ? row - 1 : row
        return other >= slot ? other + 1 : other
    }

    /// iOS's rubber band: half speed at first, and never as far as `room`.
    private static func band(_ pull: Double, room: Double) -> Double { room * (1 - 1 / (0.55 * pull / room + 1)) }
}
