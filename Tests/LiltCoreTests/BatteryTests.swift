import Testing
@testable import LiltCore

@Suite("Battery events")
struct BatteryTests {
    private func snap(_ level: Double, plugged: Bool = false, charging: Bool = false, lowPower: Bool = false) -> PowerSnapshot {
        PowerSnapshot(level: level, isCharging: charging, isPluggedIn: plugged, isLowPowerMode: lowPower)
    }

    @Test func firstReadingAnnouncesNothing() {
        #expect(BatteryEvents.event(from: nil, to: snap(0.05)) == nil)
    }

    @Test func plugAndUnplug() {
        #expect(BatteryEvents.event(from: snap(0.5), to: snap(0.5, plugged: true, charging: true)) == .chargingStarted)
        #expect(BatteryEvents.event(from: snap(0.5, plugged: true, charging: true), to: snap(0.5)) == .chargingStopped)
    }

    @Test func fullOnConnectIsNotCharging() {
        #expect(BatteryEvents.event(from: snap(1), to: snap(1, plugged: true)) == .full)
        // Some adapters report a brief top-up; the charging state still decides.
        #expect(BatteryEvents.event(from: snap(1), to: snap(1, plugged: true, charging: true)) == .chargingStarted)
    }

    @Test func chargingStartsWhilePlugged() {
        // A charge limit or optimised charging held the battery at 80 %, then let it charge.
        #expect(BatteryEvents.event(from: snap(0.8, plugged: true), to: snap(0.8, plugged: true, charging: true)) == .chargingStarted)
        // The same reading again is not a new moment.
        #expect(BatteryEvents.event(from: snap(0.8, plugged: true, charging: true), to: snap(0.81, plugged: true, charging: true)) == nil)
    }

    @Test func pluggedButHeldIsQuiet() {
        // Plugged in below full, but the charge is held: nothing is charging, so nothing peeks.
        #expect(BatteryEvents.event(from: snap(0.8), to: snap(0.8, plugged: true)) == nil)
        // And a pause in charging while plugged in, below full, is not "On battery".
        #expect(BatteryEvents.event(from: snap(0.8, plugged: true, charging: true), to: snap(0.8, plugged: true)) == nil)
    }

    @Test func thresholdsFireOnceOnTheWayDown() {
        #expect(BatteryEvents.event(from: snap(0.21), to: snap(0.20)) == .low)
        #expect(BatteryEvents.event(from: snap(0.20), to: snap(0.19)) == nil)
        #expect(BatteryEvents.event(from: snap(0.11), to: snap(0.10)) == .critical)
        // Climbing back above and dipping again is a new crossing.
        #expect(BatteryEvents.event(from: snap(0.19), to: snap(0.21)) == nil)
        #expect(BatteryEvents.event(from: snap(0.21), to: snap(0.20)) == .low)
    }

    /// The charger is too weak for the work the Mac is doing: it is plugged in and still runs down.
    @Test func aChargerThatCannotKeepUpStillWarns() {
        #expect(BatteryEvents.event(from: snap(0.21, plugged: true), to: snap(0.20, plugged: true)) == .low)
        #expect(BatteryEvents.event(from: snap(0.11, plugged: true), to: snap(0.10, plugged: true)) == .critical)
    }

    @Test func noLowWarningsAsTheChargerGoesInOrWhileItCharges() {
        // Asleep on battery from 30 % to 15 %, then plugged in. Charging starts a moment later.
        #expect(BatteryEvents.event(from: snap(0.30), to: snap(0.15, plugged: true)) == nil)
        #expect(BatteryEvents.event(from: snap(0.21, plugged: true, charging: true), to: snap(0.20, plugged: true, charging: true)) == nil)
    }

    @Test func fullChargeAndLowPowerMode() {
        #expect(BatteryEvents.event(from: snap(0.99, plugged: true, charging: true), to: snap(1, plugged: true)) == .full)
        #expect(BatteryEvents.event(from: snap(0.6), to: snap(0.6, lowPower: true)) == .lowPowerOn)
    }

    @Test func warningsAreUrgent() {
        #expect(BatteryEvents.priority(for: .low) == .urgent)
        #expect(BatteryEvents.priority(for: .critical) == .urgent)
        #expect(BatteryEvents.priority(for: .chargingStarted) == .ambient)
    }
}
