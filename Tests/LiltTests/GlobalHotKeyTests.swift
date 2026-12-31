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

    /// macOS answers a press with an event that carries the registered ID, sent to this process.
    @Test func aPressOfTheShortcutIsReported() throws {
        let hotKey = GlobalHotKey(), line = GlobalHotKey(id: 2)
        var presses = 0
        hotKey.onPress = { presses += 1 }
        line.onPress = { Issue.record("The quick line heard the island's shortcut.") }
        line.set(IslandShortcut(keyCode: 79, modifiers: [.control, .option, .shift, .command]))
        defer { line.set(nil) }
        hotKey.set(IslandShortcut(keyCode: 90, modifiers: [.control, .option, .shift, .command]))
        try #require(hotKey.status == .active)
        var event: EventRef?
        #expect(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event) == noErr)
        var id = EventHotKeyID(signature: 0x4C_49_4C_54, id: 1)
        #expect(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  MemoryLayout<EventHotKeyID>.size, &id) == noErr)
        SendEventToEventTarget(event, GetApplicationEventTarget())
        #expect(presses == 1)
        hotKey.set(nil)
        SendEventToEventTarget(event, GetApplicationEventTarget())
        #expect(presses == 1)
        ReleaseEvent(event)
    }

    /// Both shortcuts rest while one is recorded, so the other's keys can be seen, and both answer again after it.
    /// The keys that one shortcut has already stay its own, and the other one says that they are taken.
    @Test func recordingTheKeysOfTheOtherLeavesThemToIt() throws {
        final class Desk { var held: [IslandShortcut] = [] }
        final class Held {
            let end: () -> Void
            init(_ end: @escaping () -> Void) { self.end = end }
            deinit { end() }
        }
        let desk = Desk()
        func hotKey() -> GlobalHotKey {
            GlobalHotKey { shortcut, _ throws(GlobalHotKey.Problem) in
                guard !desk.held.contains(shortcut) else { throw .usedByAnotherApp }
                desk.held.append(shortcut)
                return Held { desk.held.removeAll { $0 == shortcut } }
            }
        }
        let island = hotKey(), line = hotKey()
        (island.other, line.other) = (line, island)
        island.set(controlOptionL)
        line.record { line.set($0) }
        #expect(line.pressed(try key(37, "l", [.control, .option])))
        #expect(island.status == .active && line.status == .failed(.usedByAnotherApp))
        // Once the other gives them up, they answer.
        island.set(nil)
        #expect(island.status == .off && line.status == .active)
        line.set(nil)
        #expect(desk.held.isEmpty)
    }

    @Test func theOtherShortcutRestsWhileOneIsRecorded() throws {
        var held: [ObjectIdentifier: IslandShortcut] = [:]
        final class Held {
            let end: () -> Void
            init(_ end: @escaping () -> Void) { self.end = end }
            deinit { end() }
        }
        func hotKey() -> GlobalHotKey {
            GlobalHotKey { shortcut, _ in
                let key = NSObject()
                held[ObjectIdentifier(key)] = shortcut
                return Held { held[ObjectIdentifier(key)] = nil }
            }
        }
        let island = hotKey(), line = hotKey()
        (island.other, line.other) = (line, island)
        let k = IslandShortcut(keyCode: 40, modifiers: .option)!
        island.set(controlOptionL)
        line.set(k)
        #expect(held.count == 2)
        line.record { line.set($0) }
        #expect(held.isEmpty)
        #expect(line.pressed(try key(37, "l", [.control, .option])))
        #expect(held.count == 2 && line.status == .active && island.status == .active)
        // From one recording straight to the other.
        line.record { line.set($0) }
        island.record { island.set($0) }
        #expect(held.isEmpty && island.isRecording && !line.isRecording)
        island.stopRecording()
        #expect(held.count == 2 && line.status == .active && island.status == .active)
        island.set(nil)
        line.set(nil)
        #expect(held.isEmpty)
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
        #expect(Preferences(defaults: defaults).shortcut == nil)
        defaults.set("controlOptionL", forKey: "shortcut")
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.shortcut == controlOptionL)
        preferences.shortcut = IslandShortcut(keyCode: 49, modifiers: .command)
        #expect(Preferences(defaults: defaults).shortcut == IslandShortcut(keyCode: 49, modifiers: .command))
        preferences.shortcut = nil
        #expect(defaults.string(forKey: "shortcut") == "none")
    }

    private func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: false, keyCode: code))
    }
}
