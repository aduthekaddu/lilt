import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Battery glyph")
struct BatteryGlyphTests {
    /// A charger that cannot keep up: the cable is in, and the words beside the glyph say "Low battery".
    @Test func itIsNotGreenWhileTheIslandWarns() {
        func isGreen(_ event: BatteryContent.Event, charging: Bool = false) -> Bool {
            BatteryGlyph.color(for: BatteryContent(level: 0.2, isCharging: charging, isPluggedIn: true, event: event)) == LiltStyle.charging
        }
        #expect(!isGreen(.low) && !isGreen(.critical))
        #expect(isGreen(.chargingStarted, charging: true) && isGreen(.full))
    }
}
