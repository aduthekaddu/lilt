import AppKit
import Carbon.HIToolbox
import LiltCore

/// The user's shortcuts, one `GlobalHotKey` for each action.
@MainActor
final class HotKeys {
    var onPress: (ShortcutAction) -> Void = { _ in }
    private let keys: [ShortcutAction: GlobalHotKey]

    init(register: @escaping (IslandShortcut, @escaping @MainActor () -> Void) throws(GlobalHotKey.Problem) -> AnyObject = CarbonHotKey.init,
         isTaken: @escaping (IslandShortcut) -> Bool = SystemHotKeys.have) {
        keys = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, GlobalHotKey(register: register, isTaken: isTaken)) })
        for (action, key) in keys {
            key.onPress = { [weak self] in self?.onPress(action) }
            // All of them rest while one is recorded, so that the keys of any of them can be seen.
            key.onRecording = { [weak self] isRecording in
                guard let self else { return }
                let others = keys.filter { $0.key != action }.values
                if isRecording { others.first { $0.isRecording }?.stopRecording() }
                for key in others { key.rest(isRecording) }
            }
        }
    }

    subscript(action: ShortcutAction) -> GlobalHotKey { keys[action]! }

    func set(_ shortcuts: Shortcuts) {
        let wanted = ShortcutAction.allCases.map { (key: self[$0], shortcut: shortcuts[$0], owner: shortcuts.owner(insteadOf: $0)) }
        // Keys can go from one action to another, so all that change are given up before any is asked for.
        for (key, shortcut, owner) in wanted where !key.has(shortcut, owner: owner) { key.set(nil) }
        for (key, shortcut, owner) in wanted { key.set(shortcut, owner: owner) }
    }

    func stopRecording() {
        for key in keys.values { key.stopRecording() }
    }

    /// Looks again at the ones that failed: the keys may be free by now.
    func retry() {
        for key in keys.values { key.retry() }
    }
}

/// One system-wide shortcut, and the recording of a new one. While a shortcut is being
/// recorded nothing is registered, so the keys reach Settings even if they are the ones in use.
@MainActor @Observable
final class GlobalHotKey {
    enum Problem: Error, Equatable {
        case usedByAnotherApp
        /// Another action of Lilt's has the same keys.
        case usedByLilt(ShortcutAction)
        /// macOS takes a press of these keys for something of its own.
        case usedByMacOS
        /// macOS refused for another reason.
        case refused
    }

    enum Status: Equatable {
        case off
        case active
        case failed(Problem)
        /// Waiting for the keys. `needsModifier` after a key that cannot be a shortcut on its own.
        case recording(needsModifier: Bool)
    }

    private(set) var status = Status.off
    @ObservationIgnored var onPress: () -> Void = {}
    /// Called as a recording starts and as it ends.
    @ObservationIgnored var onRecording: (Bool) -> Void = { _ in }
    @ObservationIgnored private var shortcut: IslandShortcut?
    @ObservationIgnored private var owner: ShortcutAction?
    @ObservationIgnored private var isResting = false
    /// Registered with macOS for as long as it is held.
    @ObservationIgnored private var registration: AnyObject?
    @ObservationIgnored private var recording: (keys: Any?, onRecord: (IslandShortcut) -> Void)?
    @ObservationIgnored private let register: (IslandShortcut, @escaping @MainActor () -> Void) throws(Problem) -> AnyObject
    @ObservationIgnored private let isTaken: (IslandShortcut) -> Bool

    init(register: @escaping (IslandShortcut, @escaping @MainActor () -> Void) throws(Problem) -> AnyObject = CarbonHotKey.init,
         isTaken: @escaping (IslandShortcut) -> Bool = { _ in false }) {
        self.register = register
        self.isTaken = isTaken
    }

    var isRecording: Bool { if case .recording = status { true } else { false } }

    /// Replaces the shortcut; nil turns it off. `owner` is another action that has the same keys and keeps them.
    func set(_ shortcut: IslandShortcut?, owner: ShortcutAction? = nil) {
        guard !has(shortcut, owner: owner) else { return }
        self.shortcut = shortcut
        self.owner = owner
        if !isRecording { apply() }
    }

    func has(_ shortcut: IslandShortcut?, owner: ShortcutAction?) -> Bool { shortcut == self.shortcut && owner == self.owner }

    /// Answers nothing until it is told to go on.
    func rest(_ isResting: Bool) {
        self.isResting = isResting
        apply()
    }

    func retry() {
        if case .failed = status { apply() }
    }

    /// Hands the next shortcut pressed in Lilt to `onRecord`. Escape cancels.
    func record(_ onRecord: @escaping (IslandShortcut) -> Void) {
        guard !isRecording else { return }
        onRecording(true)
        registration = nil
        status = .recording(needsModifier: false)
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.pressed(event) == true ? nil : event
        }
        recording = (keys, onRecord)
    }

    /// Goes back to answering the shortcut. This registers it again even if it is the same one,
    /// so recording a shortcut that failed is another try.
    func stopRecording() {
        guard let recording else { return }
        if let keys = recording.keys { NSEvent.removeMonitor(keys) }
        self.recording = nil
        apply()
        onRecording(false)
    }

    /// A key pressed in Lilt. True when it was meant for the recording.
    func pressed(_ event: NSEvent) -> Bool {
        guard let recording else { return false }
        let modifiers = IslandShortcut.Modifiers(event.modifierFlags)
        if event.keyCode == kVK_Escape, modifiers.isEmpty {
            stopRecording()
        } else if event.window?.performKeyEquivalent(with: event) == true {
            // The window's own keys, such as Command-W, keep their meaning.
            stopRecording()
        } else if let shortcut = IslandShortcut(keyCode: event.keyCode, modifiers: modifiers) {
            recording.onRecord(shortcut)
            stopRecording()
        } else {
            status = .recording(needsModifier: true)
        }
        return true
    }

    private func apply() {
        registration = nil
        guard !isResting else { return }
        guard let shortcut else {
            status = .off
            return
        }
        if let owner {
            status = .failed(.usedByLilt(owner))
            return
        }
        do {
            registration = try register(shortcut) { [weak self] in self?.onPress() }
            status = isTaken(shortcut) ? .failed(.usedByMacOS) : .active
        } catch {
            status = .failed(error)
        }
    }
}

/// One hot key through Carbon's `RegisterEventHotKey`, which needs no permission: the system
/// delivers only this key combination, and only as an event to this app, so it costs nothing
/// until it is pressed. Registered from `init` to `deinit`.
private final class CarbonHotKey {
    private let onPress: @MainActor () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4C_49_4C_54   // "LILT"
    /// Tells it from Lilt's other keys, whose handlers hear of this one too.
    private let number: UInt32
    /// Counted on the main thread, as everything here.
    private nonisolated(unsafe) static var count: UInt32 = 0

    /// The handler goes in first, so a key that could never reach it is not registered.
    init(_ shortcut: IslandShortcut, onPress: @escaping @MainActor () -> Void) throws(GlobalHotKey.Problem) {
        self.onPress = onPress
        Self.count += 1
        number = Self.count
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = Unmanaged<CarbonHotKey>.fromOpaque(context).takeUnretainedValue()
            guard status == noErr, id.signature == CarbonHotKey.signature, id.id == key.number else { return OSStatus(eventNotHandledErr) }
            let onPress = key.onPress
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { onPress() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { throw .refused }
        // macOS reports a clash only between apps that both ask for the keys exclusively.
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.modifiers.carbon,
                                         EventHotKeyID(signature: Self.signature, id: number), GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &hotKey)
        guard status == noErr else { throw status == OSStatus(eventHotKeyExistsErr) ? .usedByAnotherApp : .refused }
    }

    /// Carbon holds an unretained pointer to this object, so nothing may outlive it.
    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

/// The keys macOS answers itself, such as Spotlight's or a screenshot's. An app can register them too, and then never
/// hears of a press.
enum SystemHotKeys {
    static func have(_ shortcut: IslandShortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        let all = IslandShortcut.Modifiers([.control, .option, .shift, .command]).carbon
        return keys.contains { key in
            key["kHISymbolicHotKeyEnabled"] as? Bool == true && key["kHISymbolicHotKeyCode"] as? Int == Int(shortcut.keyCode)
                && UInt32(truncatingIfNeeded: key["kHISymbolicHotKeyModifiers"] as? Int ?? 0) & all == shortcut.modifiers.carbon
        }
    }
}

private extension IslandShortcut.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }

    var carbon: UInt32 {
        var mask = 0
        if contains(.control) { mask |= controlKey }
        if contains(.option) { mask |= optionKey }
        if contains(.shift) { mask |= shiftKey }
        if contains(.command) { mask |= cmdKey }
        return UInt32(mask)
    }
}

extension IslandShortcut {
    /// "⌃⌥L"
    @MainActor var title: String { modifiers.symbols + keyName }
    /// "Control Option L", for VoiceOver.
    @MainActor var spokenTitle: String { (modifiers.names.map(\.capitalized) + [keyName]).joined(separator: " ") }

    /// Keys that print nothing of their own.
    private static let namedKeys: [Int: String] = {
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        let others = [kVK_Space: "Space", kVK_Return: "Return", kVK_ANSI_KeypadEnter: "Enter", kVK_Tab: "Tab",
                      kVK_Escape: "Escape", kVK_Delete: "Delete", kVK_ForwardDelete: "Forward Delete", kVK_Help: "Help",
                      kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
                      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        return functionKeys.enumerated().reduce(into: others) { $0[$1.element] = "F\($1.offset + 1)" }
    }()

    /// What the key prints in the current keyboard layout.
    @MainActor private var keyName: String {
        if let name = Self.namedKeys[Int(keyCode)] { return name }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(keyCode)" }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress, keyCode, UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
                           characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "Key \(keyCode)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}
