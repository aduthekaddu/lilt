import Foundation

/// The key that opens the floating tray when it is held during a file drag, for people who would rather not shake the
/// pointer. None by default. Finder copies a file that is dropped with Option held, and moves one dropped with Command held.
public enum TrayKey: String, Sendable, CaseIterable, Codable {
    case none, option, control, shift, command
}

/// Recognises a key held during one drag: down without a break for `duration`. The key is looked at, not heard, so a key
/// that was already down when the drag turned out to carry files counts from the first look. Reports at most once; make a
/// new one for each drag.
public struct KeyHold: Sendable {
    /// Long enough that a key touched by chance, or pressed on the way to another, opens nothing.
    public static let duration: TimeInterval = 0.2

    public private(set) var hasFired = false
    /// The first look of the present hold.
    private var downSince: TimeInterval?
    private var lastLook = -TimeInterval.infinity

    public init() {}

    /// Notes whether the key is down at `time`, in seconds, and returns true on the one look that completes the hold.
    /// A look from before the last one is ignored.
    public mutating func look(isDown: Bool, at time: TimeInterval) -> Bool {
        guard !hasFired, time.isFinite, time >= lastLook else { return false }
        lastLook = time
        guard isDown else {
            downSince = nil
            return false
        }
        let since = downSince ?? time
        downSince = since
        // A millisecond short still counts: looks come on a timer, and 0.3 - 0.1 is a little less than 0.2.
        guard time - since >= Self.duration - 0.001 else { return false }
        hasFired = true
        return true
    }
}
