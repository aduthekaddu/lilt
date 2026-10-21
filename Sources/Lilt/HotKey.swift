import Carbon.HIToolbox
import Foundation

/// The shortcuts offered for opening and closing the island.
enum IslandShortcut: String, CaseIterable {
    case none, controlOptionSpace, controlOptionL, optionCommandL

    var title: String {
        switch self {
        case .none: "None"
        case .controlOptionSpace: "⌃⌥Space"
        case .controlOptionL: "⌃⌥L"
        case .optionCommandL: "⌥⌘L"
        }
    }

    /// Carbon virtual key code and modifier mask.
    var key: (code: UInt32, modifiers: UInt32)? {
        switch self {
        case .none: nil
        case .controlOptionSpace: (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        case .controlOptionL: (UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey))
        case .optionCommandL: (UInt32(kVK_ANSI_L), UInt32(optionKey | cmdKey))
        }
    }
}

/// One system-wide hot key through Carbon's `RegisterEventHotKey`, which needs no permission:
/// the system delivers only this key combination, and only as an event to this app, so it
/// costs nothing until it is pressed.
@MainActor
final class GlobalHotKey {
    var onPress: () -> Void = {}
    private(set) var shortcut = IslandShortcut.none
    /// False when another app already holds the combination.
    private(set) var isRegistered = false
    // Read in `deinit`, which is not isolated; every other use is on the main actor.
    nonisolated(unsafe) private var hotKey: EventHotKeyRef?
    nonisolated(unsafe) private var handler: EventHandlerRef?
    private nonisolated static let signature: OSType = 0x4C_49_4C_54   // "LILT"

    /// Carbon holds an unretained pointer to this object, so nothing may outlive it.
    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    /// Replaces the current hot key; `.none` unregisters it. The handler goes in first, so a key
    /// that could never reach it is not registered; if either step fails, nothing stays registered
    /// and `isRegistered` is false.
    func set(_ shortcut: IslandShortcut) {
        guard shortcut != self.shortcut else { return }
        unregister()
        self.shortcut = shortcut
        guard let key = shortcut.key else { return }
        guard installHandler() else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        if RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            hotKey = ref
            isRegistered = true
        } else {
            unregister()
        }
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        isRegistered = false
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        var installed: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
            // Carbon delivers application events on the main thread.
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.onPress() }
            return noErr
        }, 1, &pressed, context, &installed)
        guard status == noErr, let installed else { return false }
        handler = installed
        return true
    }
}
