import LiltCore
import SwiftUI

struct IslandSettings: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section("Opening") {
                Toggle("Open when the pointer rests on the notch", isOn: $preferences.expandOnHover)
                LabeledContent("Rest before opening") {
                    Slider(value: $preferences.hoverDelay, in: IslandBehavior.hoverDelayRange)
                        .frame(width: 200)
                    Text(String(format: "%.2f s", preferences.hoverDelay)).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
                .disabled(!preferences.expandOnHover)
                LabeledContent("Wait before closing") {
                    Slider(value: $preferences.collapseDelay, in: 0.1...1.5)
                        .frame(width: 200)
                    Text(String(format: "%.2f s", preferences.collapseDelay)).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
                Toggle("Swipe down with two fingers to open, up to dismiss", isOn: $preferences.swipeGestures)
                Toggle("Haptic feedback when it opens", isOn: $preferences.haptics)
            }
            Section {
                Toggle("Shake while dragging to open a tray", isOn: $preferences.shakeForTray)
                Picker("Shake sensitivity", selection: $preferences.shakeSensitivity) {
                    Text("Low").tag(ShakeSensitivity.low.rawValue)
                    Text("Medium").tag(ShakeSensitivity.medium.rawValue)
                    Text("High").tag(ShakeSensitivity.high.rawValue)
                }
                .pickerStyle(.segmented)
                .disabled(!preferences.shakeForTray)
                Toggle("Open the shelf when a drag comes near the notch", isOn: $preferences.openShelfOnApproach)
            } header: {
                Text("Dragging files")
            } footer: {
                Text("Lilt follows only drags of files, and only while the mouse button is held.")
                    .foregroundStyle(.secondary)
            }
            Section("Fullscreen apps") {
                Toggle("Hide activities in fullscreen apps", isOn: $preferences.hideInFullscreen)
                Toggle("Keep volume and brightness HUDs", isOn: $preferences.hudsInFullscreen)
                    .disabled(!preferences.hideInFullscreen)
            }
        }
        .formStyle(.grouped)
    }
}
