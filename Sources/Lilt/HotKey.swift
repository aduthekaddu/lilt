import AppKit
import Carbon.HIToolbox
import LiltCore

/// The island's system-wide shortcut, and the recording of a new one. While a shortcut is being
/// recorded nothing is registered, so the keys reach Settings even if they are the ones in use.
@MainActor @Observable
final class GlobalHotKey {
    enum Problem: Error {
        case usedByAnotherApp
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
    @ObservationIgnored private var shortcut: IslandShortcut?
    /// Registered with macOS for as long as it is held.
    @ObservationIgnored private var registration: AnyObject?
    @ObservationIgnored private var recording: (keys: Any?, onRecord: (IslandShortcut) -> Void)?
    /// The other shortcut. It rests while this one is recorded, so that its keys can be seen too.
    @ObservationIgnored weak var other: GlobalHotKey?
    @ObservationIgnored private let register: (IslandShortcut, @escaping @MainActor () -> Void) throws(Problem) -> AnyObject

    /// `id` tells one shortcut of Lilt's from another. Every handler hears of all of them.
    convenience init(id: UInt32 = 1) {
        self.init(register: { shortcut, onPress throws(Problem) in try CarbonHotKey(shortcut, id: id, onPress: onPress) })
    }

    init(register: @escaping (IslandShortcut, @escaping @MainActor () -> Void) throws(Problem) -> AnyObject) { self.register = register }

    var isRecording: Bool { if case .recording = status { true } else { false } }

    /// Replaces the shortcut; nil turns it off.
    func set(_ shortcut: IslandShortcut?) {
        guard shortcut != self.shortcut else { return }
        self.shortcut = shortcut
        guard !isRecording else { return }
        apply()
        // The other one may have waited for these keys.
        if let other, case .failed = other.status { other.apply() }
    }

    /// Hands the next shortcut pressed in Lilt to `onRecord`. Escape cancels.
    func record(_ onRecord: @escaping (IslandShortcut) -> Void) {
        guard !isRecording else { return }
        // If the other one was being recorded, its end registers both again.
        other?.stopRecording()
        registration = nil
        other?.registration = nil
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
        // The other one had its keys first. If they are the same now, it is this one that says so.
        other?.apply()
        apply()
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
        guard let shortcut else {
            status = .off
            return
        }
        do {
            registration = try register(shortcut) { [weak self] in self?.onPress() }
            status = .active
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
    private let id: UInt32

    /// The handler goes in first, so a key that could never reach it is not registered.
    init(_ shortcut: IslandShortcut, id: UInt32, onPress: @escaping @MainActor () -> Void) throws(GlobalHotKey.Problem) {
        self.id = id
        self.onPress = onPress
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = Unmanaged<CarbonHotKey>.fromOpaque(context).takeUnretainedValue()
            guard status == noErr, id.signature == CarbonHotKey.signature, id.id == key.id else { return OSStatus(eventNotHandledErr) }
            let onPress = key.onPress
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { onPress() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { throw .refused }
        // macOS reports a clash only between apps that both ask for the keys exclusively.
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.modifiers.carbon,
                                         EventHotKeyID(signature: Self.signature, id: id), GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &hotKey)
        guard status == noErr else { throw status == OSStatus(eventHotKeyExistsErr) ? .usedByAnotherApp : .refused }
    }

    /// Carbon holds an unretained pointer to this object, so nothing may outlive it.
    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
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
