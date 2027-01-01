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

    /// There is no Edit menu to give them to the search field.
    @Test func theEditingKeysReachAField() throws {
        let rig = SettingsRig()
        defer { rig.close() }
        let window = rig.controller.makeWindow()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(text)
        #expect(window.makeFirstResponder(text))
        text.string = "glass"
        text.setSelectedRange(NSRange(location: 5, length: 0))
        let commandA = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        #expect(window.performKeyEquivalent(with: commandA))
        #expect(text.selectedRange() == NSRange(location: 0, length: 5))
    }

    /// Typed and pressed as at the keyboard: Command-F, a word, Return.
    @Test func returnInTheSearchOpensTheResult() async throws {
        let rig = SettingsRig()
        defer { rig.close() }
        let window = rig.controller.makeWindow(), state = rig.controller.state
        window.layoutIfNeeded()
        func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        }
        let commandF = try press("f", 3, .command)
        await until(looks: 500) { window.performKeyEquivalent(with: commandF) && (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let editor = try #require(window.firstResponder as? NSTextView, "Command-F did not go to the search.")
        editor.insertText("glas", replacementRange: NSRange(location: NSNotFound, length: 0))
        await until(looks: 500) { state.query == "glas" }
        window.sendEvent(try press("\r", 36))
        #expect(state.page == .appearance && state.found == "surfaceStyle")
        // The one chosen with the arrow keys comes before the first.
        editor.selectAll(nil)
        editor.insertText("sound", replacementRange: NSRange(location: NSNotFound, length: 0))
        await until(looks: 500) { state.query == "sound" }
        let second = SettingsItem.found(for: "sound")[1].id
        state.show(second)
        state.lit = nil
        window.sendEvent(try press("\r", 36))
        #expect(state.found == second && state.lit == second)
    }

    @Test func closingTheWindowEndsTheRecordingOfAShortcut() async throws {
        let rig = SettingsRig()
        defer { rig.close() }
        rig.controller.state.page = .shortcuts
        let window = rig.controller.makeWindow()
        await until(looks: 500) { window.title == SettingsPage.shortcuts.title }
        rig.hotKeys[.shelf].record { _ in }
        window.close()
        await until(looks: 500) { !rig.hotKeys[.shelf].isRecording }
        #expect(rig.hotKeys[.shelf].status == .off)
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
                                hotKeys: HotKeys(), state: state,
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
    let hotKeys = HotKeys { _, _ in NSObject() } isTaken: { _ in false }
    let preferences = Preferences(defaults: MemoryDefaults())

    init() {
        _ = NSApplication.shared
        controller = SettingsWindowController(preferences: preferences, hudReplacement: SystemHUDReplacement(),
                                              mediaBridge: MediaBridgeStatus(), hotKeys: hotKeys)
        controller.quickLine = .quiet()
    }

    func close() {
        controller.window?.close()
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame Settings")
    }
}
