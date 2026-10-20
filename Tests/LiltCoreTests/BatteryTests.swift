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

    @Test func thresholdsFireOnceOnTheWayDown() {
        #expect(BatteryEvents.event(from: snap(0.21), to: snap(0.20)) == .low)
        #expect(BatteryEvents.event(from: snap(0.20), to: snap(0.19)) == nil)
        #expect(BatteryEvents.event(from: snap(0.11), to: snap(0.10)) == .critical)
        // Climbing back above and dipping again is a new crossing.
        #expect(BatteryEvents.event(from: snap(0.19), to: snap(0.21)) == nil)
        #expect(BatteryEvents.event(from: snap(0.21), to: snap(0.20)) == .low)
    }

    @Test func noLowWarningsWhilePluggedIn() {
        #expect(BatteryEvents.event(from: snap(0.21, plugged: true), to: snap(0.20, plugged: true)) == nil)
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
