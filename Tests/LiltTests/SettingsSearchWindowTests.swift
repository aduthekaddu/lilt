import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// The search and the backup know every setting there is, also one that is added later.
@MainActor
@Suite("Every setting is known", .serialized)
struct EverySettingTests {
    @MainActor private final class Marked { var ids: Set<String> = [] }

    @Test func everySettingIsInTheBackupAndCanBeFound() {
        let keys = Set(Preferences.entries.map(\.key))
        #expect(keys.count == Preferences.entries.count)
        for key in Preferences.Key.allCases { #expect(keys.contains(key.rawValue) != key.isKeptToItself, "\(key)") }
        for key in keys { #expect(SettingsItem.withID(key) != nil, "The search does not know \(key).") }
        #expect(Set(SettingsItem.all.map(\.id)).count == SettingsItem.all.count)
    }

    /// Where the search leads, there is the control, and it is called what the search calls it.
    @Test(arguments: SettingsPage.allCases)
    func everyItemIsOnItsPage(_ page: SettingsPage) async throws {
        let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
        let state = SettingsState()
        state.page = page
        let marked = Marked()
        let view = SettingsPageContent(preferences: preferences, hudReplacement: SystemHUDReplacement(), mediaBridge: MediaBridgeStatus(),
                                       hotKeys: HotKeys(), state: state, loginItems: .live(debugInterface: false))
            .onPreferenceChange(SettingsItemsKey.self) { ids in MainActor.assumeIsolated { marked.ids = ids } }
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 540, height: 2400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        let expected = SettingsItem.all.filter { $0.page == page && $0.isHere }
        await until(looks: 100) { Set(expected.map(\.id)).isSubset(of: marked.ids) }
        let spoken = await SpokenElement.all(in: hosting).map(\.words)
        for item in expected {
            #expect(marked.ids.contains(item.id), "\(item.id) is not marked on \(page).")
            if ![Toolbox.hiddenKey, "about"].contains(item.id) {
                #expect(spoken.contains { $0.contains(item.title) }, "“\(item.title)” is not on \(page).")
            }
        }
    }
}

@MainActor
@Suite("Settings search and pages")
struct SettingsNavigationTests {
    @Test func whatPeopleTypeLeadsToTheControl() {
        for (query, id) in [("glass", "surfaceStyle"), ("vibration", "haptics"), ("airpods", LiltPart.audioOutput.key), ("caffeine", LiltPart.stayAwake.key),
                            ("start at login", "login"), ("export", "backup"), ("codex", "agents"), ("shelf shortcut", ShortcutAction.shelf.key), ("fullscren", "hideInFullscreen")] {
            #expect(SettingsItem.found(for: query).prefix(3).contains { $0.id == id }, "\(query) finds \(SettingsItem.found(for: query).prefix(3).map(\.id))")
        }
        #expect(SettingsItem.found(for: "xyzzy").isEmpty)
        #expect(SettingsItem.found(for: "").isEmpty)
    }

    @Test func aFoundControlOpensItsPageAndBackLeadsBack() {
        let state = SettingsState()
        #expect(!state.canGoBack && !state.canGoForward)
        state.show("surfaceStyle")
        #expect(state.page == .appearance && state.found == "surfaceStyle" && state.lit == "surfaceStyle")
        // The light goes out, and the result stays chosen until another page comes.
        state.lit = nil
        #expect(state.found == "surfaceStyle")
        // Its light goes out with the page, so that finding it again lights it up and scrolls to it once more.
        state.show("surfaceStyle")
        state.page = .motion
        #expect(state.found == nil && state.lit == nil)
        state.goBack()
        #expect(state.page == .appearance)
        state.goBack()
        state.goBack()
        #expect(state.page == .island && !state.canGoBack)
        state.goForward()
        #expect(state.page == .appearance)
        // Another way from here, so there is nothing ahead any more.
        state.page = .general
        #expect(!state.canGoForward)
        state.goBack()
        #expect(state.page == .appearance)
    }
}

@MainActor
@Suite("Settings as a file")
struct SettingsFileTests {
    private let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)

    private func changeEverything(_ preferences: Preferences) {
        for entry in Preferences.entries {
            let other: SettingsBackup.Value = switch entry.read(preferences) {
            case .flag(let isOn): .flag(!isOn)
            case .number: .number(["hoverDelay": 0.6, "collapseDelay": 1.1, "soundVolume": 0.5, "pausedLinger": 0][entry.key]!)
            case .text: .text(["motionPreset": MotionPreset.all.last!.name, "visualizer": "still", "shakeSensitivity": "high", "surfaceStyle": "glass", "accentMode": "fixed",
                               "accentColor": "#FF8800", "openSize": "large", "stepAside": "control", "companionSkin": CompanionSkin.allCases.last!.rawValue][entry.key] ?? "option+\(12 + (Preferences.entries.firstIndex { $0.key == entry.key } ?? 0) % 20)")
            case .list: .list(["pageOrder": PageKind.all.reversed().map { $0 == .home ? "home" : "\($0)".components(separatedBy: ".").last!.replacingOccurrences(of: ")", with: "") },
                               "hiddenPages": ["shelf"], "homeTools": ["notes", "focus"], "ignoredPlayers": ["com.example.player"]][entry.key]!)
            }
            #expect(entry.write(preferences, other), "\(entry.key) did not take \(other).")
            #expect(entry.read(preferences) != Preferences.firstValue(of: entry.key), "\(entry.key) stayed the same.")
        }
    }

    @Test func aNewMacGetsEverySetting() throws {
        #expect(preferences.changedEntries.isEmpty, "\(preferences.changedEntries.map(\.key))")
        changeEverything(preferences)
        #expect(preferences.changedEntries.count == Preferences.entries.count)
        let file = try preferences.backup(app: "1.2.0").data()

        let defaults = MemoryDefaults()
        let other = Preferences(defaults: defaults, macReducesMotion: false)
        var changes = 0
        other.onChange = { changes += 1 }
        let restored = other.restore(try SettingsBackup(data: file))
        #expect(restored == Preferences.Restored(count: Preferences.entries.count))
        #expect(changes == 1, "The app heard of it \(changes) times.")
        #expect(other.backup(app: "1.2.0") == preferences.backup(app: "1.2.0"))
        #expect(other.toolbox == preferences.toolbox && other.shortcuts == preferences.shortcuts)
        // It is stored, so it is there after a relaunch.
        #expect(Preferences(defaults: defaults, macReducesMotion: false).backup(app: "") == preferences.backup(app: ""))
    }

    @Test func whatThisVersionCannotUseChangesNothing() {
        let before = preferences.backup(app: "")
        let restored = preferences.restore(SettingsBackup(app: "9", settings: [
            "hoverDelay": .number(400), "openSize": .text("gigantic"), "haptics": .text("yes"), "somethingNew": .flag(true), "shortcut": .text("l"), "accentColor": .text("red"),
            "progressLine": .flag(true),
        ]))
        #expect(restored.count == 1)
        #expect(restored.leftOut == ["accentColor", "haptics", "hoverDelay", "openSize", "shortcut", "somethingNew"])
        preferences.progressLine = false
        #expect(preferences.backup(app: "") == before)
    }

    @Test func resettingGoesBackToHowLiltCame() {
        changeEverything(preferences)
        preferences.reset(preferences.changedEntries)
        #expect(preferences.changedEntries.isEmpty, "\(preferences.changedEntries.map(\.key))")
        #expect(preferences.toolbox == Toolbox(off: [.calendar]))
        #expect(preferences.shortcuts == Shortcuts())
    }
}
