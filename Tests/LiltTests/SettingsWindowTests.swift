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
            await until(looks: 500) { window.title == page.title }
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
        await until(looks: 500) { window == nil && content == nil }
        #expect(window == nil)
        #expect(content == nil)
        // Opening again shows the page it was closed on.
        let again = rig.controller.makeWindow()
        await until(looks: 500) { again.title == SettingsPage.motion.title }
        #expect(again.title == SettingsPage.motion.title)
    }

    @Test func closingTheWindowEndsTheRecordingOfAShortcut() async throws {
        let rig = SettingsRig()
        defer { rig.close() }
        rig.controller.state.page = .general
        let window = rig.controller.makeWindow()
        await until(looks: 500) { window.title == SettingsPage.general.title }
        rig.hotKey.record { _ in }
        window.close()
        await until(looks: 500) { !rig.hotKey.isRecording }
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
        #expect(await until(looks: Int(Self.twoTurns / 0.02)) { page.meter.preview > 0 })

        page.state.isOnScreen = false
        await page.takesIn()
        page.meter.zero()
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview == 0)
    }

    @Test func itStopsWhenAnotherPageIsChosen() async throws {
        let page = MotionPage()
        defer { page.close() }
        page.state.isOnScreen = true
        await until(looks: 500) { page.meter.preview > 0 }
        #expect(page.meter.preview > 0)
        page.state.page = .general
        await page.takesIn()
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
        await until(looks: 500) { page.meter.preview > 0 }
        #expect(page.meter.preview > 0)
    }

    /// Also when the setting changes while the page shows.
    @Test func itStaysStillWhileTheMacReducesMotion() async throws {
        let page = MotionPage(macReducesMotion: true)
        defer { page.close() }
        page.state.isOnScreen = true
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview == 0)
        page.preferences.macReducesMotion = false
        await until(looks: 500) { page.meter.preview > 0 }
        #expect(page.meter.preview > 0)
        page.preferences.macReducesMotion = true
        await page.takesIn()
        page.meter.zero()
        try await Task.sleep(for: .seconds(Self.twoTurns))
        #expect(page.meter.preview == 0)
    }
}

/// Order the invisible window in so SwiftUI starts the preview task inside the form. The test says whether
/// the Mac reduces motion: GitHub's runners do.
@MainActor
private final class MotionPage {
    let state = SettingsState()
    let meter = RenderMeter()
    let preferences: Preferences
    private let window: NSWindow

    init(macReducesMotion: Bool = false) {
        preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: macReducesMotion)
        _ = NSApplication.shared
        state.page = .motion
        let view = SettingsView(preferences: preferences, hudReplacement: SystemHUDReplacement(), mediaBridge: MediaBridgeStatus(),
                                hotKey: GlobalHotKey(), state: state,
                                loginItems: .live(debugInterface: false))
        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: SettingsView.width, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(\.renderMeter, meter))
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.layoutIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    /// Lets the page draw what was just changed. In looks: after a stall of the main thread a fixed time is over at once.
    func takesIn() async { _ = await until(looks: 20) { false } }
}

/// A settings window over preferences of its own.
@MainActor
private final class SettingsRig {
    let controller: SettingsWindowController
    let hotKey = GlobalHotKey { _, _ in NSObject() }
    let preferences = Preferences(defaults: MemoryDefaults())
    /// Nothing is written there.
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltSettings-\(UUID().uuidString)", isDirectory: true)

    init() {
        _ = NSApplication.shared
        controller = SettingsWindowController(preferences: preferences, hudReplacement: SystemHUDReplacement(),
                                              mediaBridge: MediaBridgeStatus(), hotKey: hotKey)
        let island = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let source = QuickLineSource(line: QuickLine(), host: ActivityHost(controller: island), reach: .init(
            timers: TimerSource(defaults: MemoryDefaults()), keepAwake: KeepAwakeSource(acquireAssertion: { _ in 1 }, releaseAssertion: { _ in }),
            clipboard: ClipboardSource(pasteboard: .withUniqueName(), storageDirectory: folder, imageDirectory: folder, frontApp: { nil }),
            send: { _ in }, model: { island.model }, media: { _ in }, openSettings: {}), file: folder.appendingPathComponent("quick-line.json"),
            apps: LineApps(folders: []), openFile: { _ in })
        controller.quickLine = (source, GlobalHotKey { _, _ in NSObject() })
    }

    func close() {
        controller.window?.close()
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame Settings")
    }
}
