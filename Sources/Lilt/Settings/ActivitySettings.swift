import LiltCore
import SwiftUI
import UniformTypeIdentifiers

struct MediaSettings: View {
    @Bindable var preferences: Preferences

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
        }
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

    var body: some View {
        Form {
            Section("Timers") {
                Toggle("Play a sound when a timer finishes", isOn: $preferences.timerSound).item(.timerSound)
                    .disabled(!preferences[.timers] && !preferences[.stayAwake])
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
