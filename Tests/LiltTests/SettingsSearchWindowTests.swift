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
                                       hotKeys: HotKeys(), quickLine: .quiet(), state: state, loginItems: .live(debugInterface: false))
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
                            ("start at login", "login"), ("export", "backup"), ("codex", "agents"), ("shelf shortcut", ShortcutAction.shelf.key), ("fullscren", "hideInFullscreen"),
                            ("plan limits", "agents"), ("Reload Custom Sounds", "customSounds")] {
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
            case .text: .text(["motionPreset": MotionPreset.all.last!.name, "visualizer": "still", "shakeSensitivity": "high", "trayKey": "shift", "surfaceStyle": "glass", "accentMode": "fixed",
                               "accentColor": "#FF8800", "openSize": "large", "stepAside": "control", "soundPalette": "glass", "companionSkin": CompanionSkin.allCases.last!.rawValue][entry.key] ?? "option+\(12 + (Preferences.entries.firstIndex { $0.key == entry.key } ?? 0) % 20)")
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
        let before = other.backup(app: "")
        let restored = other.restore(try SettingsBackup(data: file))
        #expect(restored == Preferences.Restored(count: Preferences.entries.count, before: before))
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

    /// A newer Lilt stored a palette this one does not have. Lilt is what plays and what the picker shows, and choosing
    /// it says so in the next backup, which would otherwise hold a name that is left out when it is restored.
    @Test func choosingTheShownPaletteReplacesAnUnknownOne() {
        preferences.soundPaletteName = "marimba"
        var heard = 0
        let page = IslandSettings(preferences: preferences, hear: { heard += 1 })
        #expect(page.palette.wrappedValue == "lilt")
        page.palette.wrappedValue = "lilt"
        #expect(preferences.soundPaletteName == "lilt" && heard == 1)
        page.palette.wrappedValue = "glass"
        #expect(preferences.soundPalette == .glass && heard == 2)
        // SwiftUI can write what is there already. That is no choice.
        page.palette.wrappedValue = "glass"
        #expect(heard == 2)
    }

    @Test func onlyTheLatestBackupRequestCanChangeSettings() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let files = BackupSettings.Files()
        let original = preferences.haptics
        await files.save(preferences.backup(app: ""), to: file).value
        #expect(files.outcome?.isProblem == false)
        preferences.haptics.toggle()
        let earlier = files.load(file, into: preferences)
        let later = files.load(file.appendingPathComponent("missing"), into: preferences)
        await later.value
        await earlier.value
        #expect(files.outcome?.isProblem == true)
        #expect(preferences.haptics != original)
        await files.load(file, into: preferences).value
        #expect(preferences.haptics == original)
        #expect(files.outcome?.before?.settings == ["haptics": .flag(!original)])
    }

    /// A file on a slow disk can take a while, and the user looks at another page meanwhile.
    @Test func anImportGoesOnWhileAnotherPageIsOpen() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = preferences.haptics
        try preferences.backup(app: "").data().write(to: file)
        preferences.haptics.toggle()
        let state = SettingsState()
        state.page = .backup
        let hosting = NSHostingView(rootView: SettingsPageContent(
            preferences: preferences, hudReplacement: SystemHUDReplacement(), mediaBridge: MediaBridgeStatus(), hotKeys: HotKeys(), state: state, loginItems: .live(debugInterface: false)))
        hosting.frame = NSRect(x: 0, y: 0, width: 540, height: 900)
        hosting.layoutSubtreeIfNeeded()
        let request = state.files.load(file, into: preferences)
        #expect(state.files.isBusy)
        state.page = .motion
        hosting.layoutSubtreeIfNeeded()
        await request.value
        #expect(!state.files.isBusy && preferences.haptics == original)
        #expect(state.files.outcome?.before?.settings == ["haptics": .flag(!original)])
    }

    @Test func anOversizedExportLeavesThePreviousFileAlone() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = try preferences.backup(app: "").data()
        try original.write(to: file)
        preferences.ignoredPlayers = (0..<6000).map { String(format: "com.a.x%04d", $0) }
        let files = BackupSettings.Files()
        await files.save(preferences.backup(app: ""), to: file).value
        #expect(files.outcome?.isProblem == true)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func undoingAResetKeepsALaterPageMove() {
        preferences.haptics.toggle()
        let original = preferences.haptics
        let before = preferences.reset(preferences.changedEntries)
        preferences.toolbox.move(.home, to: 0)
        preferences.restore(before)
        #expect(preferences.haptics == original)
        #expect(preferences.toolbox.pageList.first == .home)
    }

    @Test func undoingAnImportLeavesUnchangedAndUnusableEntriesAlone() {
        let original = preferences.haptics
        let restored = preferences.restore(SettingsBackup(app: "", settings: [
            "haptics": .flag(!original), Toolbox.orderKey: .list([]), "soundVolume": .number(100)
        ]))
        preferences.toolbox.move(.home, to: 0)
        preferences.soundVolume = 0.73
        preferences.restore(restored.before)
        #expect(preferences.haptics == original)
        #expect(preferences.toolbox.pageList.first == .home)
        #expect(preferences.soundVolume == 0.73)
    }

    @Test func anArrangementNeedsAKnownNameUnlessItIsEmpty() {
        let keys = [Toolbox.orderKey, Toolbox.hiddenKey, Toolbox.toolsKey]
        func file(_ names: [String]) -> SettingsBackup {
            SettingsBackup(app: "", settings: Dictionary(uniqueKeysWithValues: keys.map { ($0, .list(names)) }))
        }
        let mixed = preferences.restore(file(["unknown", "shelf", "notes"]))
        #expect(mixed.count == 3)
        #expect(preferences.toolbox.storedOrder == ["shelf"])
        #expect(preferences.toolbox.storedHidden == ["shelf"])
        #expect(preferences.toolbox.storedTools == ["notes"])
        let before = preferences.toolbox
        let invalid = preferences.restore(file(["unknown"]))
        #expect(invalid.count == 0 && invalid.leftOut == keys.sorted())
        #expect(preferences.toolbox == before)
        let cleared = preferences.restore(file([]))
        #expect(cleared.count == 3)
        #expect(preferences.toolbox.storedOrder.isEmpty)
        #expect(preferences.toolbox.storedHidden.isEmpty)
        #expect(preferences.toolbox.storedTools.isEmpty)
    }

    @Test func resettingGoesBackToHowLiltCame() {
        changeEverything(preferences)
        preferences.reset(preferences.changedEntries)
        #expect(preferences.changedEntries.isEmpty, "\(preferences.changedEntries.map(\.key))")
        #expect(preferences.toolbox == Toolbox(off: [.calendar]))
        #expect(preferences.shortcuts == Shortcuts())
    }
}
