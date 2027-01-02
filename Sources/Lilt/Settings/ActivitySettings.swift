import LiltCore
import SwiftUI
import UniformTypeIdentifiers

struct MediaSettings: View {
    @Bindable var preferences: Preferences
    let bridge: MediaBridgeStatus

    var body: some View {
        Form {
            Section {
                Toggle("Show what is playing", isOn: $preferences[.nowPlaying])
                Toggle("Show each new track as it starts", isOn: $preferences.nowPlayingPeeks).item(.nowPlayingPeeks)
                    .disabled(!preferences[.nowPlaying])
            }
            Section {
                Picker("Visualizer", selection: $preferences.visualizer) {
                    Text("Automatic").tag("auto")
                    Text("Smooth").tag("smooth")
                    Text("Efficient").tag("ticked")
                    Text("Still").tag("still")
                }
                .disabled(!preferences[.nowPlaying])
                .item(.visualizer)
            } footer: {
                Text("The visualizer is the moving bars beside a playing track. Automatic saves energy, and holds the bars still in Low Power Mode. Smooth moves them on every frame and uses more energy.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Keep a paused track", selection: $preferences.pausedLinger) {
                    ForEach(NowPlayingRules.pausedLingers, id: \.self) { Text(Self.name(ofLinger: $0)).tag($0) }
                }
                .disabled(!preferences[.nowPlaying])
                .item(.pausedLinger)
            }
            Section {
                Toggle("Look up lyrics", isOn: $preferences.looksUpLyrics).item(.looksUpLyrics)
                    .disabled(!preferences[.nowPlaying])
            } footer: {
                Text("The button beside play shows the words, and marks the line that is sung. Lilt asks \(preferences.lyricsServer.host() ?? "the server") about a song only while they show, and sends its title, artist, album and length. The answers stay on this Mac.")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(preferences.ignoredPlayers, id: \.self) { bundleID in
                    IgnoredPlayer(bundleID: bundleID) { preferences.ignoredPlayers.removeAll { $0 == bundleID } }
                }
                Button("Choose an App…", action: chooseApp)
            } header: {
                Text("Apps that never show").item(.ignoredPlayers)
            } footer: {
                Text("What these apps play stays off the island. To add the one that is playing now, right-click the island.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent {
                    Button("Restart", action: bridge.restart)
                        .disabled(!preferences[.nowPlaying])
                } label: {
                    MediaBridgeLabel(health: preferences[.nowPlaying] ? bridge.health : nil)
                }
            } header: {
                Text("Media helper").item("mediaHelper")
            } footer: {
                Text("A small program inside Lilt that hears from macOS what plays. Restart it if a track that plays does not show.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: bridge.check)
    }

    static func name(ofLinger seconds: TimeInterval) -> String {
        switch seconds {
        case 0: "Not at all"
        case ..<60: "\(Int(seconds)) seconds"
        case 60: "1 minute"
        default: "\(Int(seconds / 60)) minutes"
        }
    }

    /// The app's name without the ending, which Finder adds for a user who chose to see all of them. The identifier
    /// of an app that is no longer on this Mac.
    static func name(ofApp bundleID: String) -> String {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        let shown = FileManager.default.displayName(atPath: app.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "Never Show"
        guard panel.runModal() == .OK else { return }
        panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.forEach(preferences.ignorePlayer)
    }
}

/// How the media helper is, in a word or a sentence. Without Now Playing there is none.
private struct MediaBridgeLabel: View {
    let health: MediaBridgeHealth?

    var body: some View {
        switch health {
        case nil:
            Text("Off").foregroundStyle(.secondary)
        case .working?:
            Label { Text(MediaBridgeHealth.working.explanation) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        case .starting?:
            Label { Text(MediaBridgeHealth.starting.explanation) } icon: { ProgressView().controlSize(.small) }
        case let health?:
            Label(health.explanation, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One app that never shows, with the button that takes it back. An app that is no longer on this Mac shows
/// its identifier, and can still be taken off the list.
private struct IgnoredPlayer: View {
    let bundleID: String
    let remove: () -> Void

    var body: some View {
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let name = MediaSettings.name(ofApp: bundleID)
        LabeledContent {
            Button("Remove", action: remove).accessibilityLabel("Show \(name) again")
        } label: {
            Label {
                Text(name)
            } icon: {
                if let app {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 20, height: 20)
                } else {
                    Image(systemName: "app.dashed").frame(width: 20, height: 20)
                }
            }
        }
    }
}

struct ActivitySettings: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    /// Plays the chosen soundscape for a few seconds.
    var hear: @MainActor () -> Void = { SoundscapePlayer.shared.preview() }

    /// Choosing a soundscape lets it be heard: without that, Rain is only a word until a Focus block runs. A name this
    /// version does not know shows as what it plays, nothing.
    var soundscape: Binding<String> {
        Binding {
            preferences.focusSoundscape.rawValue
        } set: { name in
            guard name != preferences.focusSoundscapeName else { return }
            preferences.focusSoundscapeName = name
            if preferences.focusSoundscape != .off { hear() }
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Play a sound when a timer finishes", isOn: $preferences.timerSound).item(.timerSound)
                    .disabled(!preferences[.timers] && !preferences[.stayAwake])
                Picker("Sound during a Focus block", selection: soundscape) {
                    ForEach(FocusSoundscape.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice.rawValue)
                    }
                }
                .disabled(!preferences[.timers])
                .item(.focusSoundscape)
                LabeledContent("Volume during a Focus block") {
                    Slider(value: $preferences.soundscapeVolume, in: 0.1...1)
                        .frame(width: 180)
                        .accessibilityLabel(Text("Volume during a Focus block"))
                    Button("Preview") { hear() }
                        .controlSize(.small)
                }
                .disabled(!preferences[.timers] || preferences.focusSoundscape == .off)
                .item(.soundscapeVolume)
            } header: {
                Text("Timers")
            } footer: {
                Text("The sound of a Focus block fades in as the block starts, and out at a break, a pause or the end.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Replace the system volume and brightness HUD", isOn: $preferences.replaceSystemHUD).item(.replaceSystemHUD)
                if preferences.replaceSystemHUD {
                    HUDReplacementStatus(replacement: hudReplacement)
                }
            } header: {
                Text("Volume and brightness")
            } footer: {
                Text("A HUD is the display that appears when you change the volume or brightness. To replace the system's, Lilt answers those keys itself. macOS asks you to allow that, under “\(PrivacyPane.answeringKeys())” in Privacy & Security. Without it you see both. If you turn one of them off in Toolbox, macOS keeps its keys.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Upcoming events", isOn: $preferences[.calendar])
                if let note = preferences.calendarNote {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text("Shows an event ten minutes before it starts, with a Join button for video calls. Lilt asks for access to your calendars when you turn this on. Nothing leaves your Mac.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Clipboard history and quick scratchpad", isOn: $preferences[.clipboard])
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Keeps your recent clips and quick notes locally in the open island. Items from password managers and concealed pasteboard types are skipped automatically.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Vitals page", isOn: $preferences[.vitals])
                Toggle("Warn when the Mac gets hot", isOn: $preferences[.heat])
            } header: {
                Text("Your Mac")
            } footer: {
                Text("Shows how busy the processor, memory and network are, and which apps use the most. Lilt measures only while you look at the page.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Where the replacement stands. Lilt never grants the permission itself; it only opens the pane.
private struct HUDReplacementStatus: View {
    let replacement: SystemHUDReplacement

    var body: some View {
        switch replacement.status {
        case .needsAccessibility:
            LabeledContent {
                Button("Open System Settings") { replacement.openAccessibilitySettings() }
            } label: {
                Label("Needs “\(PrivacyPane.answeringKeys())”", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        case .unavailable:
            Text("Lilt could not answer the keys, so you see both HUDs.")
                .foregroundStyle(.secondary)
        case .active:
            Label("On", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        case .off:
            EmptyView()
        }
    }
}
