import Foundation

/// When Lilt gives back the memory that using it left behind.
///
/// Pictures, icons and the like are kept so that the island opens at once the next time. Nobody opens it
/// again for hours on some days, so ten minutes after it closed they go, once. The island does not have to
/// be empty for that: an agent works all day, and what is on screen is kept.
public struct IdleTrim: Equatable, Sendable {
    /// Long enough that someone who works with the island does not wait for a picture twice.
    public static let delay: TimeInterval = 10 * 60

    /// When to give the memory back; nil while the island is open and after it was done.
    public private(set) var deadline: Date?
    private var isOpen: Bool?

    public init() {}

    /// Tells it whether the island is open now. Returns whether `deadline` changed.
    @discardableResult
    public mutating func look(isOpen: Bool, now: Date) -> Bool {
        guard isOpen != self.isOpen else { return false }
        self.isOpen = isOpen
        deadline = isOpen ? nil : now.addingTimeInterval(Self.delay)
        return true
    }

    /// Whether to give the memory back now. True once for each time the island closed.
    public mutating func check(now: Date) -> Bool {
        guard let deadline, now >= deadline else { return false }
        self.deadline = nil
        return true
    }
}
