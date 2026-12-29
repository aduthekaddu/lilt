import Foundation
import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Power")
struct PowerMonitorTests {
    /// A desktop Mac has Low Power Mode and no battery to read. The bars of the visualizer rest by it.
    @Test func aMacWithoutABatteryHasLowPowerMode() async {
        var isOn = false
        var changes = 0
        let power = PowerMonitor(battery: { nil }, lowPowerMode: { isOn })
        power.onChange = { _, _ in Issue.record("There is no battery to report.") }
        power.onLowPowerModeChange = { changes += 1 }
        power.start()
        defer { power.stop() }
        #expect(!power.isLowPowerMode && changes == 0)
        isOn = true
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(await until { changes == 1 })
        #expect(power.isLowPowerMode)
    }

    /// With a battery the reading has it, so the debug interface can stand in for both.
    @Test func aReadingOfTheBatterySaysWhetherLowPowerModeIsOn() {
        let power = PowerMonitor(battery: { PowerSnapshot(level: 0.5, isCharging: false, isPluggedIn: false) }, lowPowerMode: { false })
        power.refresh()
        #expect(!power.isLowPowerMode)
        power.simulate(PowerSnapshot(level: 0.5, isCharging: false, isPluggedIn: false, isLowPowerMode: true))
        #expect(power.isLowPowerMode)
    }
}
