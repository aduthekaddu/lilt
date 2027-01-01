import Foundation

/// Whether anybody can see the island: the Mac is awake, its displays are lit, and this user's session is the one
/// on screen. Decides when Lilt rests and when it looks at the displays again.
///
/// macOS reports the parts one by one and in no fixed order, and it rearranges the displays for a moment after
/// they light up. So a wake ends in one look at everything, once the reports have been quiet for `quiet`.
public struct WakeCycle: Equatable, Sendable {
    public enum Part: String, Hashable, Sendable, CaseIterable {
        case system, displays, session
    }

    public enum Event: Equatable, Sendable {
        case slept(Part)
        case woke(Part)
        case screensChanged
        /// The wait that `.settle` asked for is over.
        case settled
    }

    public enum Effect: Equatable, Sendable {
        /// Nobody is looking: put everything away that moves or wakes the Mac.
        case rest
        /// Send `.settled` after this long. Replaces a wait already running.
        case settle(after: TimeInterval)
        /// Measure the displays and check on the helpers, then show the island.
        case recover
    }

    private enum State: Equatable, Sendable {
        case awake
        case asleep(Set<Part>)
        /// Everything is awake again, since this time.
        case waking(since: Date)
    }

    /// The displays count as settled once they have reported nothing for this long.
    public static let quiet: TimeInterval = 0.5
    /// Displays that go on reporting do not keep the island away for longer than this.
    public static let patience: TimeInterval = 3

    private var state = State.awake

    public init() {}

    /// Whether the island stays off the screen: from the first part that sleeps until the displays have settled.
    public var isResting: Bool { state != .awake }

    public mutating func handle(_ event: Event, at now: Date) -> [Effect] {
        switch (event, state) {
        case (.slept(let part), .asleep(let parts)):
            state = .asleep(parts.union([part]))
            return []
        case (.slept(let part), .waking):
            state = .asleep([part])
            return []
        case (.slept(let part), .awake):
            state = .asleep([part])
            return [.rest]
        case (.woke(let part), .asleep(let parts)):
            let left = parts.subtracting([part])
            guard left.isEmpty else {
                state = .asleep(left)
                return []
            }
            state = .waking(since: now)
            return [.settle(after: Self.quiet)]
        case (.screensChanged, .waking(let since)), (.woke, .waking(let since)):
            // A negative interval means the clock was set back while the Mac slept.
            let waited = max(0, now.timeIntervalSince(since))
            return waited + Self.quiet <= Self.patience ? [.settle(after: Self.quiet)] : []
        case (.settled, .waking):
            state = .awake
            return [.recover]
        case (.woke, .awake), (.screensChanged, .awake), (.screensChanged, .asleep), (.settled, .awake), (.settled, .asleep):
            return []
        }
    }
}
