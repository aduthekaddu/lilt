import AppKit
import Carbon.HIToolbox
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
    private let hotKeys: HotKeys
    private let loginItems: LoginItemActions
    /// Set once the island is there.
    var quickLine: QuickLineSource?
    var liltlets: LiltletSource?
    let state = SettingsState()

    /// One width for every page; the height is the user's within these limits.
    private static let heights: ClosedRange<CGFloat> = 420...960
    private static let initialHeight: CGFloat = 640
    private static let frameName = "Settings"

    init(preferences: Preferences, hudReplacement: SystemHUDReplacement, mediaBridge: MediaBridgeStatus, hotKeys: HotKeys) {
        self.preferences = preferences
        self.hudReplacement = hudReplacement
        self.mediaBridge = mediaBridge
        self.hotKeys = hotKeys
        self.loginItems = .live(debugInterface: preferences.debugInterface)
    }

    /// Opens on the page last shown, or on `page`.
    func show(_ page: SettingsPage? = nil) {
        if let page { state.page = page }
        // A permission granted since the window last opened takes effect now.
        hudReplacement.refresh()
        // Keys another app or macOS gave up since then.
        hotKeys.retry()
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
                                                                 hotKeys: hotKeys, quickLine: quickLine, liltlets: liltlets, state: state,
                                                                 loginItems: loginItems))
        hosting.sizingOptions = []
        // The page's `navigationTitle` becomes the window's title.
        hosting.sceneBridgingOptions = .title
        let window = SettingsWindow(state: state, contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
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
        hotKeys.stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        // Only one live window may hold the name, and AppKit can keep this one a moment longer.
        window?.setFrameAutosaveName("")
        window?.contentViewController = nil
        state.isOnScreen = false
        window = nil
    }
}

/// Lilt has no menu bar of its own, so the window answers the standard window shortcuts itself, and those of a window
/// with pages: Command-F for the search, Return in it for its result, Command-[ and Command-] or the mouse's side buttons
/// for back and forward.
private final class SettingsWindow: NSWindow {
    private let state: SettingsState

    init(state: SettingsState, contentRect: NSRect, styleMask: StyleMask, backing: BackingStoreType, defer flag: Bool) {
        self.state = state
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .otherMouseDown {
            switch event.buttonNumber {
            case 3: return state.goBack()
            case 4: return state.goForward()
            default: break
            }
        }
        // SwiftUI's `onSubmit(of: .search)` did not hear of it in this window (seen on macOS 27.3).
        if event.type == .keyDown, [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)), isTypingASearch,
           event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) {
            return state.showResult()
        }
        super.sendEvent(event)
    }

    /// The keys go to the search field. While an input method composes a word, Return belongs to that word.
    private var isTypingASearch: Bool {
        guard let editor = firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText() else { return false }
        return sequence(first: editor as NSView, next: \.superview).contains { $0 is NSSearchField }
    }

    private func search() {
        func field(in view: NSView) -> NSSearchField? {
            if let field = view as? NSSearchField { return field }
            for inner in view.subviews { if let found = field(in: inner) { return found } }
            return nil
        }
        if let contentView, let search = field(in: contentView) { makeFirstResponder(search) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        if let text = firstResponder as? NSText, let command = IslandPanel.editCommand(from: event), text.tryToPerform(command, with: nil) { return true }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case "f": search()
        case "[": state.goBack()
        case "]": state.goForward()
        case "w": performClose(nil)
        case "m": performMiniaturize(nil)
        default: return false
        }
        return true
    }
}
