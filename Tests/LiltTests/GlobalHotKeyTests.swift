import AppKit
import Carbon.HIToolbox
import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Global hot key")
struct GlobalHotKeyTests {
    private let controlOptionL = IslandShortcut(keyCode: 37, modifiers: [.control, .option])!

    /// Carbon refuses a combination that is already registered, in this process too.
    @Test func recordingAShortcutThatFailedTriesItAgain() throws {
        let other = GlobalHotKey()
        let hotKey = GlobalHotKey()
        other.set(controlOptionL)
        #expect(other.status == .active)
        hotKey.set(controlOptionL)
        #expect(hotKey.status == .failed(.usedByAnotherApp))
        other.set(nil)
        #expect(other.status == .off)
        hotKey.record { hotKey.set($0) }
        #expect(hotKey.pressed(try key(37, "l", [.control, .option])))
        #expect(hotKey.status == .active)
        hotKey.set(nil)
    }

    /// macOS answers a press with an event that carries the registered ID, sent to this process. Every key hears of
    /// it, and only the one it is for answers.
    @Test func aPressReachesTheKeyItIsFor() throws {
        let hotKey = GlobalHotKey(), other = GlobalHotKey()
        var presses = 0, others = 0
        hotKey.onPress = { presses += 1 }
        other.onPress = { others += 1 }
        let all: IslandShortcut.Modifiers = [.control, .option, .shift, .command]
        hotKey.set(IslandShortcut(keyCode: 90, modifiers: all))
        other.set(IslandShortcut(keyCode: 80, modifiers: all))
        try #require(hotKey.status == .active && other.status == .active)
        // The keys are counted, and these two are among the first few hundred of this run.
        try (1...500).forEach(send)
        #expect(presses == 1 && others == 1)
        hotKey.set(nil)
        try (1...500).forEach(send)
        #expect(presses == 1 && others == 2)
        other.set(nil)
    }

    private func send(_ number: Int) throws {
        var event: EventRef?
        try #require(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event) == noErr)
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: 0x4C_49_4C_54, id: UInt32(number))
        try #require(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       MemoryLayout<EventHotKeyID>.size, &id) == noErr)
        SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    /// Two actions of Lilt's with the same keys: the first keeps them, and the other says whose they are.
    @Test func aClashIsNamed() {
        var registered: [IslandShortcut] = []
        let keys = HotKeys { shortcut, _ in
            registered.append(shortcut)
            return NSObject()
        } isTaken: { $0.keyCode == 49 }
        var shortcuts = Shortcuts()
        shortcuts[.island] = controlOptionL
        shortcuts[.shelf] = controlOptionL
        shortcuts[.notes] = IslandShortcut(keyCode: 49, modifiers: .command)
        keys.set(shortcuts)
        #expect(keys[.island].status == .active)
        #expect(keys[.shelf].status == .failed(.usedByLilt(.island)))
        #expect(keys[.notes].status == .failed(.usedByMacOS))
        #expect(registered == [controlOptionL, IslandShortcut(keyCode: 49, modifiers: .command)])
        // The island gives them up, so the shelf has them.
        shortcuts[.island] = nil
        keys.set(shortcuts)
        #expect(keys[.shelf].status == .active)
    }

    /// As in an import: an action gets the keys that a later one in the list still had. macOS refuses keys that are taken.
    @Test func keysCanGoFromOneActionToAnother() {
        final class Token { let end: () -> Void; init(_ end: @escaping () -> Void) { self.end = end }; deinit { end() } }
        var taken: [IslandShortcut] = []
        let keys = HotKeys { shortcut, _ throws(GlobalHotKey.Problem) in
            guard !taken.contains(shortcut) else { throw .usedByAnotherApp }
            taken.append(shortcut)
            return Token { taken.removeAll { $0 == shortcut } }
        } isTaken: { _ in false }
        let other = IslandShortcut(keyCode: 1, modifiers: .option)!
        var shortcuts = Shortcuts()
        (shortcuts[.island], shortcuts[.nowPlaying]) = (other, controlOptionL)
        keys.set(shortcuts)
        (shortcuts[.island], shortcuts[.nowPlaying]) = (controlOptionL, other)
        keys.set(shortcuts)
        #expect(keys[.island].status == .active && keys[.nowPlaying].status == .active)
        // Both want the same: the first in the list takes them over.
        (shortcuts[.island], shortcuts[.nowPlaying]) = (other, other)
        keys.set(shortcuts)
        #expect(keys[.island].status == .active)
        #expect(keys[.nowPlaying].status == .failed(.usedByLilt(.island)))
        #expect(taken == [other])
    }

    /// Recording the keys of another action has to see them, so nothing answers meanwhile.
    @Test func allKeysRestWhileOneIsRecorded() throws {
        final class Token { let end: () -> Void; init(_ end: @escaping () -> Void) { self.end = end }; deinit { end() } }
        var held = 0
        let keys = HotKeys { _, _ in
            held += 1
            return Token { held -= 1 }
        } isTaken: { _ in false }
        var shortcuts = Shortcuts()
        shortcuts[.island] = controlOptionL
        shortcuts[.shelf] = IslandShortcut(keyCode: 1, modifiers: .option)
        keys.set(shortcuts)
        #expect(held == 2)
        keys[.notes].record { shortcuts[.notes] = $0; keys.set(shortcuts) }
        #expect(held == 0)
        // Only one is recorded at a time.
        keys[.clipboard].record { _ in }
        #expect(!keys[.notes].isRecording && keys[.clipboard].isRecording && held == 0)
        keys.stopRecording()
        #expect(held == 2)
        keys[.notes].record { shortcuts[.notes] = $0; keys.set(shortcuts) }
        #expect(keys[.notes].pressed(try key(37, "l", [.control, .option])))
        #expect(keys[.notes].status == .failed(.usedByLilt(.island)))
        #expect(held == 2)
    }

    @Test func aRefusalIsNotBlamedOnAnotherApp() {
        let hotKey = GlobalHotKey { _, _ throws(GlobalHotKey.Problem) in throw .refused }
        hotKey.set(controlOptionL)
        #expect(hotKey.status == .failed(.refused))
    }

    @Test func theKeysInUseCanBeRecordedAndEscapeKeepsThem() throws {
        var registered: [IslandShortcut] = []
        let hotKey = GlobalHotKey { shortcut, _ in
            registered.append(shortcut)
            return NSObject()
        }
        hotKey.set(controlOptionL)
        var recorded: [IslandShortcut] = []

        hotKey.record { recorded.append($0) }
        #expect(hotKey.status == .recording(needsModifier: false))
        // Another setting changed meanwhile; the app sets the same shortcut again.
        hotKey.set(controlOptionL)
        #expect(hotKey.status == .recording(needsModifier: false))
        #expect(hotKey.pressed(try key(37, "l")))
        #expect(hotKey.status == .recording(needsModifier: true))
        #expect(hotKey.pressed(try key(53, "\u{1B}")))
        #expect(recorded.isEmpty)
        #expect(hotKey.status == .active)
        #expect(registered == [controlOptionL, controlOptionL])

        hotKey.record { recorded.append($0) }
        #expect(hotKey.pressed(try key(37, "l", [.control, .option])))
        #expect(recorded == [controlOptionL])
        // The recorder's button is drawn from this, so the end of a recording has to be announced.
        hotKey.record { recorded.append($0) }
        var announced = false
        withObservationTracking { #expect(hotKey.isRecording) } onChange: { announced = true }
        hotKey.stopRecording()
        #expect(announced && !hotKey.isRecording)
        // Not recording: keys go where they were going.
        #expect(!hotKey.pressed(try key(37, "l", [.control, .option])))
    }

    @Test func aShortcutIsNamedAsOnTheKeyboard() throws {
        let space = try #require(IslandShortcut(stored: "controlOptionSpace"))
        #expect(space.title == "⌃⌥Space")
        #expect(space.spokenTitle == "Control Option Space")
        #expect(IslandShortcut(keyCode: 122, modifiers: [.command, .shift])?.title == "⇧⌘F1")
        #expect(IslandShortcut(keyCode: 90, modifiers: .option)?.title == "⌥F20")
    }

    @Test func theShortcutIsKeptInTheOldPlaceAndReadsTheOldValues() {
        let defaults = MemoryDefaults()
        #expect(Preferences(defaults: defaults).shortcuts[.island] == nil)
        defaults.set("controlOptionL", forKey: "shortcut")
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.shortcuts[.island] == controlOptionL)
        preferences.shortcuts[.island] = IslandShortcut(keyCode: 49, modifiers: .command)
        #expect(Preferences(defaults: defaults).shortcuts[.island] == IslandShortcut(keyCode: 49, modifiers: .command))
        preferences.shortcuts[.island] = nil
        #expect(defaults.string(forKey: "shortcut") == "none")
    }

    private func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: false, keyCode: code))
    }
}
