import Foundation
import LiltletKit

/// Cuts what a Liltlet writes into lines, and says when Lilt reads on. Lilt never reads faster than this, so a program
/// that writes without end fills its own side of the connection and sleeps there. It cannot make Lilt work.
public struct LiltletStream: Sendable {
    public enum Next: Equatable, Sendable {
        case readOn
        /// Reads on only after so many seconds.
        case pause(Double)
        case fail(LiltletFailure)
    }

    /// So many lines at once, and so many a second after that.
    static let burst = 30.0, perSecond = 12.0
    /// A program that has been held back for so long does not stop by itself.
    static let patience = 8.0

    private var rest = Data()
    private var lines = Self.burst
    private var filledAt: Date?
    private var heldSince: Date?

    public init() {}

    public mutating func take(_ bytes: Data, now: Date) -> (lines: [Data], next: Next) {
        if let filledAt { lines = min(Self.burst, lines + max(0, now.timeIntervalSince(filledAt)) * Self.perSecond) }
        filledAt = now
        rest.append(bytes)
        var found: [Data] = []
        while let end = rest.firstIndex(of: 0x0A) {
            let line = rest[rest.startIndex..<end]
            rest = rest[(end + 1)...]
            lines -= 1
            if !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { found.append(Data(line)) }
        }
        // The slices keep the whole buffer alive.
        rest = Data(rest)
        if rest.count > LiltletMessage.mostBytes || found.contains(where: { $0.count > LiltletMessage.mostBytes }) {
            return ([], .fail(.unreadable(LiltletProblem("", "has a line of more than \(LiltletMessage.mostBytes) bytes"))))
        }
        guard lines < 1 else {
            if lines > Self.burst / 2 { heldSince = nil }
            return (found, .readOn)
        }
        let since = heldSince ?? now
        heldSince = since
        if now.timeIntervalSince(since) > Self.patience { return (found, .fail(.tooMuch)) }
        return (found, .pause((1 - lines) / Self.perSecond))
    }
}
