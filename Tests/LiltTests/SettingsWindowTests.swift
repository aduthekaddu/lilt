import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The settings window, never ordered front.
@MainActor
@Suite("Settings window")
struct SettingsWindowTests {
    @Test func everyPageHasItsTitleAndTheSameSize() async throws {
        let rig = SettingsRig()
        defer { rig.close() }
        let window = rig.controller.makeWindow()
        let size = window.frame.size
        for page in SettingsPage.allCases {
            rig.controller.state.page = page
            await settle { window.title == page.title }
            #expect(window.title == page.title)
            #expect(window.frame.size == size)
        }
    }

    @Test func commandWClosesTheWindowAndNothingOfItStays() async throws {
        let rig = SettingsRig()
        defer { rig.close() }
        rig.controller.state.page = .motion
        weak var window: NSWindow?
        weak var content: NSView?
        try autoreleasepool {
            let made = rig.controller.makeWindow()
            made.layoutIfNeeded()
            window = made
            content = made.contentView
            let commandW = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: made.windowNumber,
                context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
            #expect(made.performKeyEquivalent(with: commandW))
        }
        #expect(rig.controller.window == nil)
        await settle { window == nil && content == nil }
        #expect(window == nil)
        #expect(content == nil)
        // Opening again shows the page it was closed on.
        let again = rig.controller.makeWindow()
        await settle { again.title == SettingsPage.motion.title }
        #expect(again.title == SettingsPage.motion.title)
    }
}

/// Waits until `done`, or gives up after two seconds.
@MainActor
private func settle(until done: () -> Bool) async {
    let end = Date().addingTimeInterval(2)
    while !done(), Date() < end { try? await Task.sleep(for: .seconds(0.02)) }
}

/// A settings window over preferences of its own.
@MainActor
private final class SettingsRig {
    let controller: SettingsWindowController
    let preferences: Preferences
    private let suite = "lilt-settings-tests-\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        _ = NSApplication.shared
        defaults = UserDefaults(suiteName: suite)!
        preferences = Preferences(defaults: defaults)
        controller = SettingsWindowController(preferences: preferences, hudReplacement: SystemHUDReplacement())
    }

    func close() {
        controller.window?.close()
        defaults.removePersistentDomain(forName: suite)
    }
}
