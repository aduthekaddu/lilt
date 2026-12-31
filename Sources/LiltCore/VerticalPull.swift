import Foundation

/// Events from a two-finger vertical trackpad gesture pulling the island open or pushing it closed.
/// Distances are normalized to physical finger motion: positive `y` moves down, negative `y` moves up.
public enum VerticalPullTouch: Equatable, Sendable {
    /// Two fingers came down. `progress` is where the island is currently drawn (0 closed, 1 open),
    /// and `distance` is the vertical travel in points between closed and open heights.
    case began(progress: Double, distance: Double, at: TimeInterval)
    /// Physical finger delta in points since the previous sample.
    case moved(x: Double, y: Double, at: TimeInterval)
    case lifted(at: TimeInterval)
    case cancelled
}

/// What the view draws during an interactive vertical pull or its settling glide.
public struct VerticalPullView: Equatable, Sendable {
    /// 0 is closed, 1 is open. Values below 0 or above 1 represent rubber-band overscroll.
    public var progress: Double
    /// The expanded page being pulled open or pushed closed.
    public var targetPage: ExpandedPage
    /// Resolved primary activity for `targetPage`, if any.
    public var targetActivity: Activity?
    /// Resolved secondary activity when `targetPage` is `.duo`.
    public var targetSecondary: Activity?

    public init(progress: Double, targetPage: ExpandedPage, targetActivity: Activity? = nil, targetSecondary: Activity? = nil) {
        self.progress = progress
        self.targetPage = targetPage
        self.targetActivity = targetActivity
        self.targetSecondary = targetSecondary
    }

    /// Expanded page opacity ramps smoothly in once the silhouette clears the wings.
    public var expandedOpacity: Double {
        min(1, max(0, (progress - 0.28) / 0.44))
    }

    /// Compact wings opacity fades cleanly away before the expanded page appears.
    public var closedOpacity: Double {
        min(1, max(0, 1 - progress / 0.28))
    }
}

/// A two-finger vertical gesture that stretches the island open on pull-down and compresses it closed
/// on push-up, settling with a catchable, velocity-preserving `SwipeGlide`.
public enum VerticalPull: Equatable, Sendable {
    /// The decision made when fingers lift or cross a dismiss threshold.
    public enum Outcome: Equatable, Sendable {
        case open(ExpandedPage)
        case close
        case dismissTransient
    }

    case idle
    case held(Grip)
    case settling(Settle)

    /// Distance before axis lock is decided, in points. Matches `Swipe.slack`.
    public static let slack: Double = 10
    /// Axis lock ratio: vertical travel must exceed horizontal drift by this factor.
    public static let straightness: Double = 1.5
    /// Pulling past this share opens on slow release; pushing below `1 - openThreshold` closes.
    public static let openThreshold: Double = 0.35
    public static let closeThreshold: Double = 0.65
    /// Minimum physical finger velocity (points per second) to flick open or closed.
    public static let flickSpeed: Double = 420
    /// Minimum physical travel (points) for a flick to count.
    public static let flickTravel: Double = 24
    /// Velocity averaging window, in seconds.
    public static let speedWindow: TimeInterval = 0.08
    /// Silence before a held gesture with a lost end event times out.
    public static let patience: TimeInterval = 3
    /// Landing buffer after a glide reaches its goal.
    public static let landing: TimeInterval = 0.1
    /// Maximum rubber-band overscroll past 1.0 or below 0.0.
    public static let maxOverscroll: Double = 0.22

    public var isHeld: Bool {
        if case .held = self { return true }
        return false
    }

    /// True once fingers have locked onto the vertical axis and are actively pulling.
    public var isSliding: Bool {
        if case .held(let grip) = self { return grip.isSliding }
        return false
    }

    public var targetPage: ExpandedPage? {
        switch self {
        case .idle: nil
        case .held(let grip): grip.targetPage
        case .settling(let settle): settle.targetPage
        }
    }

    /// Current progress (0 closed, 1 open) and target page when the silhouette is actively pulled or gliding.
    /// Nil while idle or while fingers are down before axis lock.
    public func view(at elapsed: TimeInterval = 0) -> (progress: Double, targetPage: ExpandedPage)? {
        switch self {
        case .idle:
            return nil
        case .held(let grip):
            guard grip.isSliding || grip.caughtSettling else { return nil }
            return (grip.progress, grip.targetPage)
        case .settling(let settle):
            return (settle.goal + settle.glide.offset(at: elapsed), settle.targetPage)
        }
    }

    /// Applies a trackpad touch sample. Returns an outcome when the gesture commits a state transition.
    public mutating func take(_ touch: VerticalPullTouch, isExpanded: Bool, page: ExpandedPage,
                              hasTransient: Bool, now: Date) -> Outcome? {
        switch (self, touch) {
        case (_, .began(let drawnProgress, let distance, let time)):
            let caught = if case .settling = self { true } else { false }
            let startProgress = caught ? drawnProgress : (isExpanded ? 1.0 : 0.0)
            let resolvedPage: ExpandedPage
            if case .settling(let settle) = self {
                resolvedPage = settle.targetPage
            } else {
                resolvedPage = page
            }
            self = .held(Grip(
                startedExpanded: isExpanded,
                targetPage: resolvedPage,
                startProgress: startProgress,
                caughtSettling: caught,
                distance: max(64, distance),
                at: time,
                now: now
            ))
            return nil

        case (.held(var grip), .moved(let x, let y, let time)):
            grip.move(along: y, across: x, at: time, now: now)
            if grip.wentElsewhere {
                if grip.caughtSettling {
                    settle(from: grip.progress, to: grip.startedExpanded ? 1 : 0, velocity: 0, page: grip.targetPage)
                } else {
                    self = .idle
                }
                return nil
            }
            // Pulling up while closed with a HUD or peek dismisses that transient immediately.
            if !grip.startedExpanded, !grip.caughtSettling, hasTransient, grip.isSliding, grip.travel <= -Self.flickTravel {
                self = .idle
                return .dismissTransient
            }
            self = .held(grip)
            return nil

        case (.held(let grip), .lifted(let time)):
            guard grip.isSliding || grip.caughtSettling else {
                self = .idle
                return nil
            }
            let velocity = grip.progressVelocity(at: time)
            let speed = grip.pointSpeed(at: time)
            let progress = grip.progress
            let isUpFlick = speed <= -Self.flickSpeed && grip.travel <= -Self.flickTravel
            let isDownFlick = speed >= Self.flickSpeed && grip.travel >= Self.flickTravel

            if !grip.startedExpanded, !grip.caughtSettling, hasTransient, isUpFlick || grip.travel <= -Self.flickTravel {
                self = .idle
                return .dismissTransient
            }

            let shouldOpen: Bool
            if isDownFlick {
                shouldOpen = true
            } else if isUpFlick {
                shouldOpen = false
            } else if grip.startedExpanded {
                shouldOpen = progress >= Self.closeThreshold
            } else {
                shouldOpen = progress >= Self.openThreshold
            }

            let goal = shouldOpen ? 1.0 : 0.0
            settle(from: progress, to: goal, velocity: velocity, page: grip.targetPage)
            if shouldOpen, !grip.startedExpanded { return .open(grip.targetPage) }
            if !shouldOpen, grip.startedExpanded { return .close }
            return nil

        case (.held(let grip), .cancelled):
            if grip.isSliding || grip.caughtSettling {
                settle(from: grip.progress, to: grip.startedExpanded ? 1 : 0, velocity: 0, page: grip.targetPage)
            } else {
                self = .idle
            }
            return nil

        case (.idle, _), (.settling, _):
            return nil
        }
    }

    public mutating func timeRanOut(now: Date) -> TimeInterval? {
        switch self {
        case .idle:
            return nil
        case .held(let grip):
            let quiet = now.timeIntervalSince(grip.heardAt)
            if (0..<Self.patience).contains(quiet) { return Self.patience - quiet }
            if grip.isSliding || grip.caughtSettling {
                settle(from: grip.progress, to: grip.startedExpanded ? 1 : 0, velocity: 0, page: grip.targetPage)
            } else {
                self = .idle
            }
            return nil
        case .settling:
            self = .idle
            return nil
        }
    }

    private mutating func settle(from current: Double, to goal: Double, velocity: Double, page: ExpandedPage) {
        let delta = current - goal
        if abs(delta) < 0.001 {
            self = .idle
        } else {
            let clampedVelocity: Double
            if delta * velocity > 0 {
                clampedVelocity = max(-1.5, min(1.5, velocity * 0.35))
            } else {
                clampedVelocity = max(-12, min(12, velocity))
            }
            self = .settling(Settle(targetPage: page, goal: goal, glide: SwipeGlide(offset: delta, velocity: clampedVelocity)))
        }
    }

    // MARK: - Held state

    public struct Grip: Equatable, Sendable {
        public let startedExpanded: Bool
        public let targetPage: ExpandedPage
        public let caughtSettling: Bool
        private let startRaw: Double
        private let distance: Double
        fileprivate(set) var heardAt: Date
        fileprivate private(set) var travel: Double = 0
        private var drift: Double = 0
        private var origin: Double?
        private var marks: [Mark]

        private struct Mark: Equatable {
            var time: TimeInterval
            var travel: Double
        }

        fileprivate init(startedExpanded: Bool, targetPage: ExpandedPage, startProgress: Double, caughtSettling: Bool,
                         distance: Double, at time: TimeInterval, now: Date) {
            self.startedExpanded = startedExpanded
            self.targetPage = targetPage
            self.caughtSettling = caughtSettling
            self.distance = distance
            self.heardAt = now
            self.marks = [Mark(time: time, travel: 0)]
            self.startRaw = Self.unband(startProgress)
        }

        public var isSliding: Bool { origin != nil }

        fileprivate var wentElsewhere: Bool {
            origin == nil && hypot(travel, drift) >= VerticalPull.slack
        }

        public var progress: Double { progress(at: travel) }

        fileprivate mutating func move(along: Double, across: Double, at time: TimeInterval, now: Date) {
            travel += along
            drift += across
            heardAt = now
            if origin == nil, hypot(travel, drift) >= VerticalPull.slack, abs(travel) > VerticalPull.straightness * abs(drift) {
                origin = max(-VerticalPull.slack, min(VerticalPull.slack, travel))
            }
            marks.append(Mark(time: time, travel: travel))
            marks.removeAll { time - $0.time > VerticalPull.speedWindow }
        }

        fileprivate func pointSpeed(at time: TimeInterval) -> Double {
            guard origin != nil, let first = marks.first, let last = marks.last, last.time > first.time,
                  time - last.time <= VerticalPull.speedWindow else { return 0 }
            return (last.travel - first.travel) / (last.time - first.time)
        }

        fileprivate func progressVelocity(at time: TimeInterval) -> Double {
            guard origin != nil, let first = marks.first, let last = marks.last, last.time > first.time,
                  time - last.time <= VerticalPull.speedWindow else { return 0 }
            return (progress(at: last.travel) - progress(at: first.travel)) / (last.time - first.time)
        }

        private func progress(at travel: Double) -> Double {
            let delta = origin.map { (travel - $0) / distance } ?? 0
            return Self.band(startRaw + delta)
        }

        /// Linear within `0...1`, smooth iOS rubber-band outside that range.
        private static func band(_ raw: Double) -> Double {
            if raw < 0 {
                let excess = -raw
                return -VerticalPull.maxOverscroll * (1 - 1 / (0.55 * excess / VerticalPull.maxOverscroll + 1))
            }
            if raw > 1 {
                let excess = raw - 1
                return 1 + VerticalPull.maxOverscroll * (1 - 1 / (0.55 * excess / VerticalPull.maxOverscroll + 1))
            }
            return raw
        }

        private static func unband(_ clamped: Double) -> Double {
            let limit = VerticalPull.maxOverscroll * 0.92
            if clamped < 0 {
                let y = min(-clamped, limit) / VerticalPull.maxOverscroll
                return -((1 / (1 - y) - 1) * VerticalPull.maxOverscroll / 0.55)
            }
            if clamped > 1 {
                let y = min(clamped - 1, limit) / VerticalPull.maxOverscroll
                return 1 + (1 / (1 - y) - 1) * VerticalPull.maxOverscroll / 0.55
            }
            return clamped
        }
    }

    // MARK: - Settling state

    public struct Settle: Equatable, Sendable {
        public let targetPage: ExpandedPage
        /// 0 when settling closed, 1 when settling open.
        public let goal: Double
        public let glide: SwipeGlide
    }
}
