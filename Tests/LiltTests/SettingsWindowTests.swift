import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The settings window, never ordered front. One test at a time: as in the app, only one live
/// window can hold the name its place is saved under.
@MainActor
@Suite("Settings window", .serialized)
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

    @Test func closingTheWindowEndsTheRecordingOfAShortcut() async throws {
        let rig = SettingsRig()
        defer { rig.close() }
        rig.controller.state.page = .general
        let window = rig.controller.makeWindow()
        await settle { window.title == SettingsPage.general.title }
        rig.hotKey.record { _ in }
        window.close()
        await settle { !rig.hotKey.isRecording }
        #expect(rig.hotKey.status == .off)
    }

    @Test func theWindowOpensWhereItWasClosed() {
        let rig = SettingsRig()
        defer { rig.close() }
        // Held after it closes, as AppKit may do for a moment.
        let first = rig.controller.makeWindow()
        first.setFrame(NSRect(x: 60, y: 70, width: first.frame.width, height: 500), display: false)
        first.close()
        let second = rig.controller.makeWindow()
        #expect(second !== first)
        #expect(second.frame == NSRect(x: 60, y: 70, width: first.frame.width, height: 500))
        second.setFrame(NSRect(x: 80, y: 90, width: second.frame.width, height: 520), display: false)
        second.close()
        #expect(rig.controller.makeWindow().frame == NSRect(x: 80, y: 90, width: second.frame.width, height: 520))
    }
}

/// The Motion page's preview plays only while someone can see it and wants motion.
@MainActor
@Suite("Motion preview")
struct MotionPreviewTests {
    /// Long enough for two turns of the preview, which opens or closes every 1.4 seconds.
    private static let twoTurns: TimeInterval = 3.2

    @Test func itPlaysOnScreenAndStopsWhenTheWindowIsHidden() async throws {
        let page = MotionPage()
        defer { page.close() }
        page.state.isOnScreen = true
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview >= 1)

        page.state.isOnScreen = false
        try await Task.sleep(for: .seconds(0.2))
        page.meter.zero()
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview == 0)
    }

    @Test func itStopsWhenAnotherPageIsChosen() async throws {
        let page = MotionPage()
        defer { page.close() }
        page.state.isOnScreen = true
        await settle { page.meter.preview > 0 }
        #expect(page.meter.preview > 0)
        page.state.page = .general
        try await Task.sleep(for: .seconds(0.2))
        page.meter.zero()
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview == 0)
    }

    @Test func itStaysStillWithReduceMotion() async throws {
        let page = MotionPage()
        defer { page.close() }
        page.preferences.reduceMotion = true
        page.state.isOnScreen = true
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview == 0)
        page.preferences.reduceMotion = false
        await settle { page.meter.preview > 0 }
        #expect(page.meter.preview > 0)
    }
}

/// The settings view on the Motion page, in a window that is never shown.
@MainActor
private final class MotionPage {
    let state = SettingsState()
    let meter = RenderMeter()
    let preferences: Preferences
    private let window: NSWindow
    private let suite = "lilt-motion-page-tests-\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        _ = NSApplication.shared
        defaults = UserDefaults(suiteName: suite)!
        preferences = Preferences(defaults: defaults)
        state.page = .motion
        let view = SettingsView(preferences: preferences, hudReplacement: SystemHUDReplacement(),
                                hotKey: GlobalHotKey(), state: state,
                                loginItems: .live(debugInterface: false))
        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: SettingsView.width, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(\.renderMeter, meter))
        window.layoutIfNeeded()
    }

    func close() {
        window.contentView = nil
        window.close()
        defaults.removePersistentDomain(forName: suite)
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
    let hotKey = GlobalHotKey { _, _ in NSObject() }
    let preferences: Preferences
    private let suite = "lilt-settings-tests-\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        _ = NSApplication.shared
        defaults = UserDefaults(suiteName: suite)!
        preferences = Preferences(defaults: defaults)
        controller = SettingsWindowController(preferences: preferences, hudReplacement: SystemHUDReplacement(), hotKey: hotKey)
    }

    func close() {
        controller.window?.close()
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame Settings")
        defaults.removePersistentDomain(forName: suite)
    }
}
