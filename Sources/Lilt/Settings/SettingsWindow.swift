import AppKit
import LiltCore
import SwiftUI

/// The settings window. Every control writes straight to `Preferences`, which applies changes
/// to the running island at once.
///
/// The window exists only while it is open: closing it drops the window and its views, so nothing
/// of Settings keeps running. The page last shown and the window's place are kept.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private let preferences: Preferences
    private let hudReplacement: SystemHUDReplacement
    private let mediaBridge: MediaBridgeStatus
    private let hotKey: GlobalHotKey
    private let loginItems: LoginItemActions
    /// Set once the island is there.
    var quickLine: (source: QuickLineSource, hotKey: GlobalHotKey)?
    let state = SettingsState()

    /// One width for every page; the height is the user's within these limits.
    private static let heights: ClosedRange<CGFloat> = 420...960
    private static let initialHeight: CGFloat = 640
    private static let frameName = "Settings"

    init(preferences: Preferences, hudReplacement: SystemHUDReplacement, mediaBridge: MediaBridgeStatus, hotKey: GlobalHotKey) {
        self.preferences = preferences
        self.hudReplacement = hudReplacement
        self.mediaBridge = mediaBridge
        self.hotKey = hotKey
        self.loginItems = .live(debugInterface: preferences.debugInterface)
    }

    func show() {
        // A permission granted since the window last opened takes effect now.
        hudReplacement.refresh()
        // A login item changed in System Settings since the window last opened.
        refreshLoginStatus()
        let window = window ?? makeWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Reads the login item and shows it. Does not register or unregister.
    func refreshLoginStatus() {
        state.login.refresh(status: loginItems.status)
    }

    /// The window, off screen until it is ordered front.
    func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(preferences: preferences, hudReplacement: hudReplacement, mediaBridge: mediaBridge,
                                                                 hotKey: hotKey, quickLine: quickLine, state: state, loginItems: loginItems))
        hosting.sizingOptions = []
        // The page's `navigationTitle` becomes the window's title.
        hosting.sceneBridgingOptions = .title
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: SettingsView.width, height: Self.initialHeight))
        // An empty toolbar gives the title bar its unified height.
        let toolbar = NSToolbar()
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.collectionBehavior = .fullScreenNone
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: SettingsView.width, height: Self.heights.lowerBound)
        window.contentMaxSize = NSSize(width: SettingsView.width, height: Self.heights.upperBound)
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
        window.delegate = self
        self.window = window
        return window
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        state.isOnScreen = window?.occlusionState.contains(.visible) == true
    }

    /// Keys now go to another window, so a shortcut being recorded would wait for ever.
    func windowDidResignKey(_ notification: Notification) {
        hotKey.stopRecording()
        quickLine?.hotKey.stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        // Only one live window may hold the name, and AppKit can keep this one a moment longer.
        window?.setFrameAutosaveName("")
        window?.contentViewController = nil
        state.isOnScreen = false
        window = nil
    }
}

/// Lilt has no menu bar of its own, so the window answers the standard window shortcuts itself.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case "w": performClose(nil)
        case "m": performMiniaturize(nil)
        default: return false
        }
        return true
    }
}
