import AppKit
import Carbon.HIToolbox
import LiltCore
import Quartz

/// The borderless window that hosts one island. It never resizes, and it becomes key only
/// when a deliberate open asks it to. Becoming key does not activate Lilt. The app in front
/// stays active, the way Spotlight and Control Center do.
///
/// Mouse handling is left to the window server's per-pixel hit testing: clear pixels pass
/// clicks to whatever is underneath (menu bar items included), and the island's own opaque
/// pixels receive them. `ignoresMouseEvents` is deliberately never set, because setting it
/// to either value turns that per-pixel behaviour off.
final class IslandPanel: NSPanel, CapturedByRule {
    /// True only while this panel has asked to be key. AppKit must not pick it on its own,
    /// or closing Settings could hand it the keyboard after a hover open.
    private var wantsKey = false
    private var previewURL: NSURL?
    private var keyMonitor: Any?
    /// The view that should be first responder while the panel is key, so Tab can move among controls.
    var keyContent: NSView?
    /// Plain Escape while this panel is key.
    var onEscape: (() -> Void)?
    /// Offered each key before the controls see it, while this panel is key. True when it used it.
    var onKey: ((IslandKeyChord) -> Bool)?
    /// Offered what a key writes, while this panel is key, with the key itself when it is only a part of a letter. True when a text field
    /// opens for it.
    var onType: ((String, NSEvent, _ isPart: Bool) -> Bool)?
    /// Whether an input method, as for Japanese, makes letters out of several keys now. Tests replace it.
    var composes: () -> Bool = {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let kind = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        return !CFEqual(Unmanaged<CFString>.fromOpaque(kind).takeUnretainedValue(), kTISTypeKeyboardLayout)
    }
    /// A left click claims the keyboard when this is true (the island is already open).
    var clickClaimsKey: (() -> Bool)?
    /// Called around the hide-and-show that gives up key status, so a false pointer exit is ignored.
    /// Returns a generation the later resume must match.
    var suspendPointerReports: (() -> UInt64)?
    var resumePointerReports: ((UInt64) -> Void)?
    /// While a menu is tracking, keys pass through so the menu can use them.
    var passesKeys = false
    /// Whether the user is typing in one of the island's text fields, which then gets the keys.
    var isTyping: (() -> Bool)?
    /// Escape is handled on the next turn, so hiding the panel never runs inside the key event.
    private var closeQueued = false

    /// How long pointer reports stay held after giving up key status. Long enough for the
    /// events `orderOut` queues, short enough that a real leave is seen by the next rest.
    private static let pointerSettleDelay: TimeInterval = 0.1

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above the menu bar and status items, below menus and pop-ups.
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        // Lilt is never the active app, and AppKit keeps an inactive app's tooltips to itself.
        allowsToolTipsWhenApplicationIsInactive = true
        isExcludedFromWindowsMenu = true
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    override var canBecomeKey: Bool { wantsKey }
    override var canBecomeMain: Bool { false }

    /// Makes this panel the key window without activating Lilt. If that fails, the panel
    /// does not stay eligible, so nothing later promotes it.
    func claimKey() {
        wantsKey = true
        guard !isKeyWindow else {
            installKeyMonitor()
            return
        }
        makeKey()
        if let keyContent { makeFirstResponder(keyContent) }
        guard isKeyWindow else {
            wantsKey = false
            removeKeyMonitor()
            return
        }
        installKeyMonitor()
    }

    /// Gives the keyboard back to the window that had it. The panel stays on screen.
    /// AppKit has no way to resign while a window stays visible, so this hides and shows
    /// it in one turn. A no-op when the panel is not key, so a hover close does not hide it.
    func yieldKey() {
        if previewURL != nil { QLPreviewPanel.shared()?.orderOut(nil) }
        previewURL = nil
        wantsKey = false
        removeKeyMonitor()
        guard isKeyWindow else { return }
        let generation = suspendPointerReports?() ?? 0
        orderOut(nil)
        orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pointerSettleDelay) { [weak self] in
            self?.resumePointerReports?(generation)
        }
    }

    /// Takes the keys from a text field, which keeps what was typed, and gives them to the island's own view.
    func endTyping() {
        if firstResponder is NSText { makeFirstResponder(keyContent) }
    }

    override func becomeKey() {
        super.becomeKey()
        if wantsKey { installKeyMonitor() }
    }

    override func resignKey() {
        super.resignKey()
        // Keys go elsewhere now, so a name being typed is finished.
        if isTyping?() == true { endTyping() }
        // Another window took focus, or `yieldKey` ordered us out. Do not hide again.
        wantsKey = false
        removeKeyMonitor()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, isKeyWindow, !passesKeys, isTyping?() != true, onKey?(Self.chord(from: event)) == true { return }
        // Claim before the click is delivered, so a button or a drag starts on a key window.
        // A click that closes the island yields inside `super`, and the second check sees that.
        if event.type == .leftMouseDown, clickClaimsKey?() == true { claimKey() }
        super.sendEvent(event)
        if event.type == .leftMouseDown, clickClaimsKey?() == true { claimKey() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isTyping?() == true {
            if let command = Self.editCommand(from: event), firstResponder?.tryToPerform(command, with: nil) == true { return true }
            return super.performKeyEquivalent(with: event)
        }
        guard isKeyWindow, !passesKeys, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let chord = Self.chord(from: event)
        if chord.event == .escape {
            closeFromKeyboard()
            return true
        }
        if onKey?(chord) == true { return true }
        if chord.forwardsToControls { return super.performKeyEquivalent(with: event) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isKeyWindow, !passesKeys, isTyping?() != true else {
            super.keyDown(with: event)
            return
        }
        let chord = Self.chord(from: event)
        if chord.event == .escape {
            closeFromKeyboard()
            return
        }
        guard chord.forwardsToControls else { return }
        super.keyDown(with: event)
    }

    /// One close per turn. Repeats of a held Escape collapse once.
    private func closeFromKeyboard() {
        guard !closeQueued else { return }
        closeQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.closeQueued = false
            self?.onEscape?()
        }
    }

    override func noResponder(for eventSelector: Selector) {
        // An unused key does nothing. The default beeps.
        if eventSelector == #selector(NSResponder.keyDown(with:)) { return }
        super.noResponder(for: eventSelector)
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow, !self.passesKeys, self.isTyping?() != true else { return event }
            guard event.window === self || event.window == nil else { return event }
            return self.keeps(event) ? nil : event
        }
    }

    /// Whether a key does something here, or nothing at all, instead of going on to the focused control.
    func keeps(_ event: NSEvent) -> Bool {
        let chord = Self.chord(from: event)
        if chord.event == .escape {
            closeFromKeyboard()
            return true
        }
        // A letter is a letter first. The key of `2` writes é on a French keyboard, and must not press the second button.
        let typed = Self.letters(from: event), isWord = typed?.allSatisfy(\.isLetter) == true
        func types() -> Bool { typed.map { onType?($0, event, $0.isEmpty || composes()) == true } ?? false }
        if isWord, types() { return true }
        if onKey?(chord) == true { return true }
        if !isWord, types() { return true }
        return !chord.forwardsToControls
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// What a key writes, or nil for one that does something else. An accent key writes nothing until the next one. So do the keys for the
    /// volume on some keyboards, but those are not among the letters.
    private static func letters(from event: NSEvent) -> String? {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .function]), let typed = event.characters, !typed.isEmpty || event.keyCode <= kVK_ANSI_Grave,
              typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) else { return nil }
        return typed
    }

    /// Lilt has no menu bar, so there is no Edit menu to give a text field these.
    static func editCommand(from event: NSEvent) -> Selector? {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if modifiers == [.command, .shift] { return key == "z" ? Selector(("redo:")) : nil }
        guard modifiers == .command else { return nil }
        return switch key {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": Selector(("undo:"))
        default: nil
        }
    }

    private static func chord(from event: NSEvent) -> IslandKeyChord {
        let flags = event.modifierFlags
        return IslandKeyChord(code: event.keyCode,
                              shift: flags.contains(.shift),
                              control: flags.contains(.control),
                              option: flags.contains(.option),
                              command: flags.contains(.command),
                              isRepeat: event.isARepeat)
    }
}

extension IslandPanel: QLPreviewPanelDataSource {
    func preview(_ url: URL) {
        guard let preview = QLPreviewPanel.shared() else { return }
        if preview.isVisible && previewURL == url as NSURL {
            preview.orderOut(nil)
            previewURL = nil
            return
        }
        previewURL = url as NSURL
        preview.updateController()
        preview.reloadData()
        preview.orderFront(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewURL != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewURL }
}
