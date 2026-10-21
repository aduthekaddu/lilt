import Foundation

/// The floating tray's presentations and the drops it accepted. A drop gets a ticket when it is
/// accepted and always runs to completion; the ticket only decides whether its result is still
/// shown, which is true while the tray that took it is the one on screen.
public struct TrayDrops: Sendable {
    public struct Ticket: Hashable, Sendable {
        /// Unique across every `TrayDrops` in the process (and beyond), so a ticket from one
        /// instance can never match a drop in another.
        public let drop: UUID
        public let presentation: UInt64
    }

    /// Bumped each time the tray is summoned.
    public private(set) var presentation: UInt64 = 0
    public private(set) var inFlight: Set<UUID> = []
    /// Accepted drops whose files are still being read.
    public private(set) var loading: Set<UUID> = []

    public init() {}

    public mutating func present() {
        presentation += 1
    }

    public mutating func accept() -> Ticket {
        let ticket = Ticket(drop: UUID(), presentation: presentation)
        inFlight.insert(ticket.drop)
        loading.insert(ticket.drop)
        return ticket
    }

    /// Ends the reading of a drop's files and returns whether this call ended it. The files
    /// arriving and the time limit both call it; whichever comes second does nothing.
    public mutating func finishLoading(_ ticket: Ticket) -> Bool {
        loading.remove(ticket.drop) != nil
    }

    /// Whether the drop's tray is still the one on screen.
    public func isCurrent(_ ticket: Ticket) -> Bool {
        ticket.presentation == presentation
    }

    /// Marks the drop finished and returns whether to show its result. A ticket completes once;
    /// a second completion shows nothing.
    public mutating func complete(_ ticket: Ticket) -> Bool {
        loading.remove(ticket.drop)
        guard inFlight.remove(ticket.drop) != nil else { return false }
        return isCurrent(ticket)
    }
}

/// Whether the tray should be on screen. Every show and every hide starts a new generation, and
/// work queued by one (the reveal after a show, the order-out after a hide) runs only while its
/// generation is still the latest. Hiding never touches accepted drops: they complete anyway.
public struct TrayPresence: Equatable, Sendable {
    public private(set) var generation: UInt64 = 0
    public private(set) var isShown = false

    public init() {}

    public mutating func show() -> UInt64 {
        generation += 1
        isShown = true
        return generation
    }

    public mutating func hide() -> UInt64 {
        generation += 1
        isShown = false
        return generation
    }

    public func isCurrent(_ generation: UInt64) -> Bool {
        generation == self.generation
    }
}
