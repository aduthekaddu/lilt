import Foundation

/// The floating tray's presentations and the drops it accepted. A drop gets a ticket when it is
/// accepted and always runs to completion; the ticket only decides whether its result is still
/// shown, which is true while the tray that took it is the one on screen.
public struct TrayDrops: Sendable {
    public struct Ticket: Hashable, Sendable {
        public let drop: UInt64
        public let presentation: UInt64
    }

    /// Bumped each time the tray is summoned.
    public private(set) var presentation: UInt64 = 0
    public private(set) var inFlight: Set<UInt64> = []
    private var nextDrop: UInt64 = 1

    public init() {}

    public mutating func present() {
        presentation += 1
    }

    public mutating func accept() -> Ticket {
        let ticket = Ticket(drop: nextDrop, presentation: presentation)
        nextDrop += 1
        inFlight.insert(ticket.drop)
        return ticket
    }

    /// Whether the drop's tray is still the one on screen.
    public func isCurrent(_ ticket: Ticket) -> Bool {
        ticket.presentation == presentation
    }

    /// Marks the drop finished and returns whether to show its result. A ticket completes once;
    /// a second completion shows nothing.
    public mutating func complete(_ ticket: Ticket) -> Bool {
        guard inFlight.remove(ticket.drop) != nil else { return false }
        return isCurrent(ticket)
    }
}
