import Testing
@testable import LiltCore

@Suite("Battery events")
struct BatteryTests {
    private func snap(_ level: Double, plugged: Bool = false, charging: Bool = false, lowPower: Bool = false) -> PowerSnapshot {
        PowerSnapshot(level: level, isCharging: charging, isPluggedIn: plugged, isLowPowerMode: lowPower)
    }

    /// The first step of a Mac that has not been warned yet.
    private func event(from previous: PowerSnapshot?, to current: PowerSnapshot) -> BatteryContent.Event? {
        var events = BatteryEvents()
        return events.event(from: previous, to: current)
    }

    @Test func firstReadingAnnouncesNothing() {
        #expect(event(from: nil, to: snap(0.05)) == nil)
    }

    @Test func plugAndUnplug() {
        #expect(event(from: snap(0.5), to: snap(0.5, plugged: true, charging: true)) == .chargingStarted)
        #expect(event(from: snap(0.5, plugged: true, charging: true), to: snap(0.5)) == .chargingStopped)
    }

    @Test func fullOnConnectIsNotCharging() {
        #expect(event(from: snap(1), to: snap(1, plugged: true)) == .full)
        // Some adapters report a brief top-up; the charging state still decides.
        #expect(event(from: snap(1), to: snap(1, plugged: true, charging: true)) == .chargingStarted)
    }

    @Test func chargingStartsWhilePlugged() {
        // A charge limit or optimised charging held the battery at 80 %, then let it charge.
        #expect(event(from: snap(0.8, plugged: true), to: snap(0.8, plugged: true, charging: true)) == .chargingStarted)
        // The same reading again is not a new moment.
        #expect(event(from: snap(0.8, plugged: true, charging: true), to: snap(0.81, plugged: true, charging: true)) == nil)
    }

    @Test func pluggedButHeldIsQuiet() {
        // Plugged in below full, but the charge is held: nothing is charging, so nothing peeks.
        #expect(event(from: snap(0.8), to: snap(0.8, plugged: true)) == nil)
        // And a pause in charging while plugged in, below full, is not "On battery".
        #expect(event(from: snap(0.8, plugged: true, charging: true), to: snap(0.8, plugged: true)) == nil)
    }

    @Test func thresholdsFireOnceOnTheWayDown() {
        #expect(event(from: snap(0.21), to: snap(0.20)) == .low)
        #expect(event(from: snap(0.20), to: snap(0.19)) == nil)
        #expect(event(from: snap(0.11), to: snap(0.10)) == .critical)
    }

    /// What is announced as one reading follows another.
    private func announced(_ readings: [PowerSnapshot]) -> [BatteryContent.Event] {
        var events = BatteryEvents()
        return zip(readings, readings.dropFirst()).compactMap { events.event(from: $0, to: $1) }
    }

    private func announced(_ levels: Double...) -> [BatteryContent.Event] { announced(levels.map { snap($0, plugged: true) }) }

    @Test func aLevelThatSwingsAroundAThresholdWarnsOnce() {
        #expect(announced(0.21, 0.20, 0.21, 0.20, 0.19, 0.24, 0.20) == [.low])
        #expect(announced(0.11, 0.10, 0.11, 0.10, 0.09, 0.14, 0.10) == [.critical])
    }

    /// The level climbs because the weak charger does charge for a while, so charging alone is no recovery.
    @Test func chargingForAMomentDoesNotRepeatTheWarning() {
        #expect(announced([snap(0.21, plugged: true), snap(0.20, plugged: true), snap(0.20, plugged: true, charging: true),
                           snap(0.21, plugged: true, charging: true), snap(0.21, plugged: true), snap(0.20, plugged: true)])
            == [.low, .chargingStarted])
    }

    @Test func aLowBatteryStillWarnsAtTheCriticalLevel() {
        #expect(announced(0.21, 0.20, 0.21, 0.15, 0.11, 0.10) == [.low, .critical])
        // Whoever was warned at the lower one needs no milder warning on a small way up.
        #expect(announced(0.11, 0.10, 0.21, 0.20) == [.critical])
        #expect(announced(0.21, 0.08, 0.21, 0.20) == [.critical])
    }

    @Test func aLevelThatHasRecoveredWarnsAgain() {
        #expect(announced(0.21, 0.20, 0.26, 0.20) == [.low, .low])
        #expect(announced(0.11, 0.10, 0.16, 0.10) == [.critical, .critical])
        #expect(announced(0.21, 0.20, 0.10, 0.26, 0.20, 0.10) == [.low, .critical, .low, .critical])
    }

    /// Asleep from 30 % to 15 %, plugged in for a few minutes and out again: nobody has said that it is low.
    @Test func aWarningThatWasNeverGivenIsStillDue() {
        #expect(announced([snap(0.30), snap(0.15, plugged: true), snap(0.15, plugged: true, charging: true),
                           snap(0.22, plugged: true, charging: true), snap(0.22), snap(0.20)])
            == [.chargingStarted, .chargingStopped, .low])
    }

    /// The charger is too weak for the work the Mac is doing: it is plugged in and still runs down.
    @Test func aChargerThatCannotKeepUpStillWarns() {
        #expect(event(from: snap(0.21, plugged: true), to: snap(0.20, plugged: true)) == .low)
        #expect(event(from: snap(0.11, plugged: true), to: snap(0.10, plugged: true)) == .critical)
    }

    @Test func noLowWarningsAsTheChargerGoesInOrWhileItCharges() {
        // Asleep on battery from 30 % to 15 %, then plugged in. Charging starts a moment later.
        #expect(event(from: snap(0.30), to: snap(0.15, plugged: true)) == nil)
        #expect(event(from: snap(0.21, plugged: true, charging: true), to: snap(0.20, plugged: true, charging: true)) == nil)
    }

    @Test func fullChargeAndLowPowerMode() {
        #expect(event(from: snap(0.99, plugged: true, charging: true), to: snap(1, plugged: true)) == .full)
        #expect(event(from: snap(0.6), to: snap(0.6, lowPower: true)) == .lowPowerOn)
    }

    @Test func warningsAreUrgent() {
        #expect(BatteryEvents.priority(for: .low) == .urgent)
        #expect(BatteryEvents.priority(for: .critical) == .urgent)
        #expect(BatteryEvents.priority(for: .chargingStarted) == .ambient)
    }
}
