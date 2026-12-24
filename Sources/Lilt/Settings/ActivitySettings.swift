import LiltCore
import SwiftUI

struct MediaSettings: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Picker("Visualizer", selection: $preferences.visualizer) {
                    Text("Automatic").tag("auto")
                    Text("Smooth").tag("smooth")
                    Text("Efficient").tag("ticked")
                    Text("Still").tag("still")
                }
            } footer: {
                Text("Automatic moves the bars at an efficient 15 frames a second and holds them still in Low Power Mode. Smooth animates every frame at a higher cost to the window server.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ActivitySettings: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement

    var body: some View {
        Form {
            Section("Moments") {
                Toggle("Peek when a new track starts", isOn: $preferences.nowPlayingPeeks)
                Toggle("Battery moments", isOn: $preferences.batteryMoments)
                Toggle("Drives connecting, with Eject", isOn: $preferences.drives)
                Toggle("Audio output changes", isOn: $preferences.audioOutputChanges)
                Toggle("Play a sound when a timer finishes", isOn: $preferences.timerSound)
            }
            Section {
                Toggle("Volume", isOn: $preferences.volumeHUD)
                Toggle("Brightness", isOn: $preferences.brightnessHUD)
                Toggle("Replace the system volume and brightness HUD", isOn: $preferences.replaceSystemHUD)
                if preferences.replaceSystemHUD {
                    HUDReplacementStatus(replacement: hudReplacement)
                }
            } header: {
                Text("HUDs")
            } footer: {
                Text("Replacing the system HUD makes Lilt answer the volume and brightness keys itself, so only its HUD appears. This needs the Accessibility permission; without it, the system's HUD appears beside Lilt's. Keys for a HUD that is off stay with the system.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Upcoming events", isOn: $preferences.upcomingEvents)
                if let note = preferences.calendarNote {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text("Shows an event ten minutes before it starts, with a Join button for video calls. Turning it on asks for access to your calendars; nothing leaves your Mac.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Where the replacement stands. Lilt never grants the permission itself; it only opens the pane.
private struct HUDReplacementStatus: View {
    let replacement: SystemHUDReplacement

    var body: some View {
        switch replacement.status {
        case .needsAccessibility:
            LabeledContent {
                Button("Open Accessibility Settings") { replacement.openAccessibilitySettings() }
            } label: {
                Label("Needs Accessibility", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        case .unavailable:
            Text("Lilt could not watch the keys, so the system's HUD still appears beside Lilt's.")
                .foregroundStyle(.secondary)
        case .active:
            Label("On", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        case .off:
            EmptyView()
        }
    }
}
