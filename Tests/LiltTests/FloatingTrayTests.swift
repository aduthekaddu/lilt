import AppKit
import Testing
@testable import Lilt

@MainActor
@Suite("Floating tray", .serialized)
struct FloatingTrayTests {
    /// Summons the tray and moves it far off every display before anything is drawn.
    private func summon(_ tray: FloatingTray) throws -> TrayPanel {
        let others = NSApplication.shared.windows
        tray.show(at: .zero)
        let panel = try #require(NSApplication.shared.windows.lazy.compactMap { $0 as? TrayPanel }.first { !others.contains($0) })
        panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        return panel
    }

    /// Whether `panel` leaves the screen within a few seconds; the main thread may be busy with other tests.
    private func leaves(_ panel: TrayPanel) async throws -> Bool {
        for _ in 0..<100 where panel.isVisible { try await Task.sleep(for: .milliseconds(50)) }
        return !panel.isVisible
    }

    /// The button comes up in the same moment the shake summons the tray, before the tray has
    /// drawn its first frame. Nothing was dropped on it, so it leaves.
    @Test func aDragThatEndsAsTheTrayAppearsTakesItAway() async throws {
        let tray = FloatingTray()
        let panel = try summon(tray)
        tray.dragEnded()
        #expect(panel.isVisible)
        #expect(try await leaves(panel))
        panel.close()
    }

    @Test func theTrayStaysWhileTheDragGoesOn() async throws {
        let tray = FloatingTray()
        let panel = try summon(tray)
        try await Task.sleep(for: .seconds(0.8))
        #expect(panel.isVisible)
        tray.dragEnded()
        #expect(try await leaves(panel))
        panel.close()
    }
}
