import AppKit
import LiltCore
import SwiftUI
@testable import Lilt

/// Home with other tools than it comes with, and the settings page that chooses them.
extension GalleryScene {
    private static func home(_ name: String, _ tools: [HomeTool], feed: @escaping (Rig) -> Void = { _ in }) -> GalleryScene {
        GalleryScene(name: "home-tools-" + name, look: .open(nil)) { rig in
            var toolbox = Toolbox(chosenTools: tools)
            toolbox.move(.home, to: 0)
            feed(rig)
            rig.controller.send(.setBehavior(IslandBehavior(haptics: false, toolbox: toolbox)))
        }
    }

    /// An activity for every page there is, as on a very busy day.
    private static func everyPage(_ rig: Rig) {
        for part in LiltPart.allCases where part.hasPage {
            rig.host.upsert(Activity(id: ActivityID(part.rawValue), source: part.sources[0], priority: .active,
                                     content: .generic(GenericContent(title: part.title, subtitle: part.detail, symbol: part.symbol)), startedAt: rig.clock))
        }
    }

    static let homeTools: [GalleryScene] = [
        home("first", HomeTool.atFirst),
        home("awake", HomeTool.atFirst) { $0.controller.state.isKeepAwakeActive = true },
        home("four", [.focus, .stayAwake, .timers, .clipboard]),
        home("all", HomeTool.allCases, feed: everyPage),
        home("timers-first", [.timers, .notes, .clipboard]),
        home("timers-between", [.focus, .timers, .notes]),
        home("no-timers", [.clipboard, .notes, .focus, .settings]),
        home("one", [.stayAwake]),
        home("none", []),
        home("none-busy", [], feed: everyPage),
    ]

    /// The whole settings window's content, light and dark.
    static func drawSettings(to folder: URL) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (name, arrange) in arrangements {
                for isDark in [false, true] {
                    let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
                    arrange(preferences)
                    let page = ToolboxSettings(preferences: preferences, isOnScreen: true)
                        .formStyle(.grouped)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, isDark ? .dark : .light)
                    let file = folder.appendingPathComponent("settings-\(name)-\(isDark ? "dark" : "light").png")
                    group.addTask { try await draw(page, canvas: CGSize(width: 540, height: 1240), to: file, appearance: NSAppearance(named: isDark ? .darkAqua : .aqua)) }
                }
            }
            for page in SettingsPage.allCases where page != .toolbox {
                let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false), state = SettingsState(), keys = HotKeys { _, _ in NSObject() } isTaken: { $0.keyCode == 49 }
                state.page = page
                arrangements[1].1(preferences)
                preferences.shortcuts[.island] = IslandShortcut(keyCode: 37, modifiers: [.control, .option])
                preferences.shortcuts[.shelf] = IslandShortcut(keyCode: 37, modifiers: [.control, .option])
                preferences.shortcuts[.notes] = IslandShortcut(keyCode: 49, modifiers: .command)
                preferences.shortcuts[.agents] = IslandShortcut(keyCode: 0, modifiers: [.option, .command])
                preferences.shortcuts[.line] = IslandShortcut(keyCode: 40, modifiers: [.control, .option])
                keys.set(preferences.shortcuts)
                let quickLine = QuickLineSource.quiet { book in
                    book.snippets = [LineSnippet(name: "sig", text: "Best, Ada"), LineSnippet(name: "addr", text: "12 Byron Street, London")]
                    book.commands = [LineCommand(name: "deploy", script: "make deploy", showsOutput: true)]
                }
                let view = SettingsPageContent(preferences: preferences, hudReplacement: SystemHUDReplacement(), mediaBridge: MediaBridgeStatus(health: .working),
                                               hotKeys: keys, quickLine: quickLine, state: state, loginItems: .live(debugInterface: false))
                    .environment(\.foundItem, page == .island ? "haptics" : nil)
                    .background(Color(nsColor: .windowBackgroundColor))
                group.addTask { try await draw(view, canvas: CGSize(width: 540, height: 900), to: folder.appendingPathComponent("settings-page-\(page).png"), appearance: NSAppearance(named: .aqua)) }
            }
            // Live bars, before macOS was asked, allowed and not allowed.
            for (name, leave) in [("asks", SoundLeave.State.unknown), ("hears", .given), ("deaf", .missing)] {
                let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
                preferences.visualizer = "live"
                let page = MediaSettings(preferences: preferences, bridge: MediaBridgeStatus(health: .working), sound: SoundLeave(leave), listenAgain: {})
                    .formStyle(.grouped)
                    .background(Color(nsColor: .windowBackgroundColor))
                group.addTask { try await draw(page, canvas: CGSize(width: 540, height: 560), to: folder.appendingPathComponent("settings-live-\(name).png"), appearance: NSAppearance(named: .aqua)) }
            }
            for query in ["glass", "sound", "xyzzy"] {
                let found = SettingsState()
                found.query = query
                let window = SettingsView(preferences: Preferences(defaults: MemoryDefaults(), macReducesMotion: false), hudReplacement: SystemHUDReplacement(),
                                          mediaBridge: MediaBridgeStatus(health: .working), hotKeys: HotKeys(), state: found, loginItems: .live(debugInterface: false))
                group.addTask { try await draw(window, canvas: CGSize(width: SettingsView.width, height: 640), to: folder.appendingPathComponent("settings-search-\(query).png")) }
            }
            let state = SettingsState()
            state.page = .toolbox
            state.isOnScreen = true
            let window = SettingsView(preferences: Preferences(defaults: MemoryDefaults(), macReducesMotion: false), hudReplacement: SystemHUDReplacement(),
                                      mediaBridge: MediaBridgeStatus(health: .working), hotKeys: HotKeys(), state: state, loginItems: .live(debugInterface: false))
            group.addTask { try await draw(window, canvas: CGSize(width: SettingsView.width, height: 640), to: folder.appendingPathComponent("settings-window.png")) }
            try await group.waitForAll()
        }
    }

    private static let arrangements: [(String, @MainActor (Preferences) -> Void)] = [
        ("first", { _ in }),
        ("arranged", { preferences in
            preferences.toolbox.move(.home, to: 0)
            preferences.toolbox.move(.part(.clipboard), to: 1)
            preferences.toolbox.setHidden(.part(.shelf), true)
            preferences[.agents] = false
            preferences[.timers] = false
            preferences[.drives] = false
            preferences.toolbox.set(.notes, onHome: true)
            preferences.toolbox.set(.stayAwake, onHome: false)
        }),
        ("home-hidden", { preferences in
            preferences.toolbox.setHidden(.home, true)
            preferences[.calendar] = true
            preferences.calendarNote = "Lilt can't read your calendars. Allow it in System Settings › Privacy & Security › Calendars."
            preferences.surfaceStyle = SurfaceStyle.glass.rawValue
            HomeTool.allCases.forEach { preferences.toolbox.set($0, onHome: true) }
        }),
    ]
}
