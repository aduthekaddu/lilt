import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Battery source")
struct BatterySourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let source = BatterySource(monitor: PowerMonitor(battery: { nil }, lowPowerMode: { false }), peekDuration: 2.8)

    /// Whether the battery falling to `level` on battery power is announced.
    private func announces(fallTo level: Double) -> Bool {
        source.powerChanged(from: PowerSnapshot(level: level + 0.01, isCharging: false, isPluggedIn: false),
                            to: PowerSnapshot(level: level, isCharging: false, isPluggedIn: false))
        defer { controller.send(.end(BatterySource.activityID)) }
        return controller.model.activities[BatterySource.activityID] != nil
    }

    /// While it is off nobody follows the level, so a recharge in that time is not seen.
    @Test func aWarningIsDueAgainAfterThePartWasOff() {
        let host = ActivityHost(controller: controller)
        let parts = PartSources { $0 == .battery ? [source] : [] }
        var toolbox = Toolbox()
        parts.follow(toolbox, host: host)
        #expect(announces(fallTo: 0.20))
        parts.follow(toolbox, host: host)
        #expect(!announces(fallTo: 0.20), "Another setting's change brought the warning back.")
        toolbox.set(.battery, on: false)
        parts.follow(toolbox, host: host)
        #expect(!announces(fallTo: 0.20))
        toolbox.set(.battery, on: true)
        parts.follow(toolbox, host: host)
        #expect(announces(fallTo: 0.20))
    }
}
