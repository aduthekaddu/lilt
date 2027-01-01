import LiltCore
import SwiftUI

struct IslandSettings: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section("Opening") {
                Toggle("Open when the pointer rests on the notch", isOn: $preferences.expandOnHover).item(.expandOnHover)
                DelaySlider(title: "Rest before opening", seconds: $preferences.hoverDelay, range: IslandBehavior.hoverDelayRange)
                    .item(.hoverDelay)
                    .disabled(!preferences.expandOnHover)
                DelaySlider(title: "Wait before closing", seconds: $preferences.collapseDelay, range: 0.1...1.5)
                    .item(.collapseDelay)
                Toggle("Swipe down with two fingers to open, up to close", isOn: $preferences.swipeGestures).item(.swipeGestures)
                Toggle("Swipe sideways to change pages, up or down to change agents", isOn: $preferences.swipeBetweenPages).item(.swipeBetweenPages)
                Toggle("Show a third live activity beside the left wing", isOn: $preferences.dualBubbles).item(.dualBubbles)
                Toggle("Open in Duo split view when two activities run", isOn: $preferences.autoDuo).item(.autoDuo)
                Toggle("Haptic feedback", isOn: $preferences.haptics).item(.haptics)
            }
            Section {
                Picker("Step aside while I hold", selection: $preferences.stepAside) {
                    Text("Nothing").tag(StepAsideKey.none.rawValue)
                    Text("⌥ Option").tag(StepAsideKey.option.rawValue)
                    Text("⌃ Control").tag(StepAsideKey.control.rawValue)
                    Text("⌘ Command").tag(StepAsideKey.command.rawValue)
                }
                .item(.stepAside)
                Toggle("Rest longer after the pointer hits the top of the screen", isOn: $preferences.guardsTopEdge).item(.guardsTopEdge)
                    .disabled(!preferences.expandOnHover)
            } header: {
                Text("Staying out of your way")
            } footer: {
                Text("Hold the key and move onto the island: it hides until you let go, and clicks reach the menu bar under it. The longer rest is for people who aim for a browser's tabs and hit the notch.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Shake while dragging to open a tray", isOn: $preferences.shakeForTray).item(.shakeForTray)
                Picker("Shake sensitivity", selection: $preferences.shakeSensitivity) {
                    Text("Low").tag(ShakeSensitivity.low.rawValue)
                    Text("Medium").tag(ShakeSensitivity.medium.rawValue)
                    Text("High").tag(ShakeSensitivity.high.rawValue)
                }
                .pickerStyle(.segmented)
                .disabled(!preferences.shakeForTray)
                .item(.shakeSensitivity)
                Picker("Hold while dragging to open a tray", selection: $preferences.trayKey) {
                    Text("Nothing").tag(TrayKey.none.rawValue)
                    Text("⌥ Option").tag(TrayKey.option.rawValue)
                    Text("⌃ Control").tag(TrayKey.control.rawValue)
                    Text("⇧ Shift").tag(TrayKey.shift.rawValue)
                    Text("⌘ Command").tag(TrayKey.command.rawValue)
                }
                .item(.trayKey)
                Toggle("Open the shelf when a drag comes near the notch", isOn: $preferences.openShelfOnApproach).item(.openShelfOnApproach)
            } header: {
                Text("Dragging files")
            } footer: {
                Text(preferences[.shelf] ? "Lilt follows only drags of files, and only while the mouse button is held. A key opens the tray once it has been down for a moment. Held as you drop, Option makes Finder copy the files and Command makes it move them."
                    : "The shelf is off in Toolbox, so Lilt takes no files and follows no drags.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!preferences[.shelf])
            Section {
                Toggle("Tactile sounds", isOn: $preferences.soundsEnabled).item(.soundsEnabled)
                Toggle("Interface clicks and opens", isOn: $preferences.uiSoundsEnabled).item(.uiSoundsEnabled)
                    .disabled(!preferences.soundsEnabled)
                Toggle("End an agent's turn with its own tune", isOn: $preferences.playsTurns).item(.playsTurns)
                    .disabled(!preferences.soundsEnabled || !preferences[.agents])
                LabeledContent("Volume") {
                    Slider(value: $preferences.soundVolume, in: 0.05...0.80)
                        .frame(width: 180)
                        .disabled(!preferences.soundsEnabled)
                        .accessibilityLabel(Text("Sound volume"))
                    Button("Preview") {
                        SoundEngine.shared.volume = Float(preferences.soundVolume)
                        SoundEngine.shared.play(.agentDone)
                    }
                    .controlSize(.small)
                    .disabled(!preferences.soundsEnabled)
                }
                .item(.soundVolume)
                Picker("Sound palette", selection: palette) {
                    ForEach(SoundPalette.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice.rawValue)
                    }
                }
                .disabled(!preferences.soundsEnabled)
                .item(.soundPalette)
                HStack {
                    Button("Open Sounds Folder") { SoundEngine.shared.revealCustomFolder() }
                    Spacer()
                    Button("Reload Custom Sounds") { SoundEngine.shared.reload() }
                }
                .controlSize(.small)
                .item("customSounds")
            } header: {
                Text("Sound")
            } footer: {
                Text("Drop custom .wav or .mp3 files named after any cue (open, close, approval, agentDone, timerDone) in the folder to replace the built-in tones. A file there plays whatever the palette.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Fullscreen apps") {
                Toggle("Hide activities in fullscreen apps", isOn: $preferences.hideInFullscreen).item(.hideInFullscreen)
                Toggle("Keep volume and brightness HUDs", isOn: $preferences.hudsInFullscreen).item(.hudsInFullscreen)
                    .disabled(!preferences.hideInFullscreen)
            }
        }
    }

    /// Choosing a palette plays a cue in it, as choosing an alert sound does in System Settings. A name this
    /// version does not know shows as the palette that plays, Lilt.
    private var palette: Binding<String> {
        Binding {
            preferences.soundPalette.rawValue
        } set: { name in
            guard name != preferences.soundPalette.rawValue else { return }
            preferences.soundPaletteName = name
            SoundEngine.shared.volume = Float(preferences.soundVolume)
            SoundEngine.shared.palette = preferences.soundPalette
            SoundEngine.shared.play(.approve)
        }
    }
}

private struct DelaySlider: View {
    let title: String
    @Binding var seconds: Double
    let range: ClosedRange<Double>

    var body: some View {
        LabeledContent(title) {
            Slider(value: $seconds, in: range)
                .frame(width: 200)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(String(format: "%.2f seconds", seconds)))
            Text(String(format: "%.2f s", seconds)).monospacedDigit().frame(width: 52, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}
