import Foundation

/// One reading of the internal battery.
public struct PowerSnapshot: Equatable, Sendable {
    public var level: Double
    public var isCharging: Bool
    public var isPluggedIn: Bool
    public var isLowPowerMode: Bool
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?

    public init(level: Double, isCharging: Bool, isPluggedIn: Bool, isLowPowerMode: Bool = false,
                minutesToEmpty: Int? = nil, minutesToFull: Int? = nil) {
        self.level = min(1, max(0, level))
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.isLowPowerMode = isLowPowerMode
        self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull
    }
}

/// Decides which battery moments deserve the island. Only transitions count, so a reading that
/// repeats never re-announces itself. A level that climbs back over a threshold and falls again does.
public enum BatteryEvents {
    public static let lowThreshold = 0.20
    public static let criticalThreshold = 0.10

    /// The moment `current` is worth announcing after `previous`, if any.
    ///
    /// "Charging" follows the charging state, not the cable: it is announced when charging
    /// starts, whether the cable was just connected or charging resumed while it stayed in (after
    /// a charge limit or optimised charging held it). Connecting while full is "Fully charged";
    /// connecting without charging starting (a held charge below full) announces nothing.
    /// Unplugging is "On battery" (`chargingStopped`).
    public static func event(from previous: PowerSnapshot?, to current: PowerSnapshot) -> BatteryContent.Event? {
        guard let previous else { return nil }
        if current.isCharging, !previous.isCharging { return .chargingStarted }
        if !current.isPluggedIn, previous.isPluggedIn { return .chargingStopped }
        if current.isLowPowerMode, !previous.isLowPowerMode { return .lowPowerOn }
        // Plugged in, the battery still runs down when the charger is too weak for the work being done.
        if !current.isPluggedIn || (previous.isPluggedIn && !current.isCharging) {
            if current.level <= criticalThreshold, previous.level > criticalThreshold { return .critical }
            if current.level <= lowThreshold, previous.level > lowThreshold { return .low }
        }
        if current.isPluggedIn, current.level >= 1, previous.level < 1 || !previous.isPluggedIn { return .full }
        return nil
    }

    public static func content(for snapshot: PowerSnapshot, event: BatteryContent.Event) -> BatteryContent {
        BatteryContent(level: snapshot.level, isCharging: snapshot.isCharging, isPluggedIn: snapshot.isPluggedIn,
                       isLowPowerMode: snapshot.isLowPowerMode,
                       minutesRemaining: snapshot.isPluggedIn ? snapshot.minutesToFull : snapshot.minutesToEmpty,
                       event: event)
    }

    public static func priority(for event: BatteryContent.Event) -> ActivityPriority {
        switch event {
        case .low, .critical: .urgent
        default: .ambient
        }
    }
}
