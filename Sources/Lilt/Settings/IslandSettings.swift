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
                Toggle("Open the shelf when a drag comes near the notch", isOn: $preferences.openShelfOnApproach).item(.openShelfOnApproach)
            } header: {
                Text("Dragging files")
            } footer: {
                Text(preferences[.shelf] ? "Lilt follows only drags of files, and only while the mouse button is held."
                    : "The shelf is off in Toolbox, so Lilt takes no files and follows no drags.")
                    .foregroundStyle(.secondary)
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
                Text("Drop custom .wav or .mp3 files named after any cue (open, close, approval, agentDone, timerDone) in the folder to replace the built-in tones.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                CapturePreview(mode: preferences.captureHiding, motion: preferences.motion)
                    .frame(maxWidth: .infinity)
                Picker("In pictures and calls, others see", selection: $preferences.captureHiding) {
                    Text("Lilt as it is").tag(CaptureHiding.nothing)
                    Text("Lilt without private things").tag(CaptureHiding.privateParts)
                    Text("No Lilt").tag(CaptureHiding.everything)
                }
                .item(.captureHiding)
            } header: {
                Text("Screenshots and screen sharing")
            } footer: {
                Text("Checked with macOS screenshots and screen recording. An app that reads the screen in another way may still see Lilt.")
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

private struct CapturePreview: View {
    let mode: CaptureHiding
    let motion: MotionSystem

    private var description: String {
        switch mode {
        case .nothing: "Others see the music and the request."
        case .privateParts: "Others can see the music, but only you see the request."
        case .everything: "Others see only the notch."
        }
    }

    var body: some View {
        let spring = motion.spring(.content)
        ZStack(alignment: .top) {
            LinearGradient(colors: [LiltStyle.defaultAccent, LiltStyle.rest], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(.black.opacity(0.42))
            Rectangle().fill(LiltStyle.track).frame(height: 18)
            VStack(spacing: 4) {
                ZStack {
                    let wings = UnevenRoundedRectangle(bottomLeadingRadius: 7, bottomTrailingRadius: 7)
                    if mode == .everything {
                        wings.strokeBorder(LiltStyle.tertiary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    } else {
                        wings.fill(.black)
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(LinearGradient(colors: [LiltStyle.timer, LiltStyle.warning], startPoint: .top, endPoint: .bottomTrailing))
                                .frame(width: 12, height: 12)
                            Spacer()
                            HStack(spacing: 1) {
                                ForEach([5, 10, 7, 12, 4], id: \.self) { height in
                                    Capsule().fill(LiltStyle.timer).frame(width: 2, height: CGFloat(height))
                                }
                            }
                        }
                        .padding(.horizontal, 7)
                    }
                    UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5)
                        .fill(.black).frame(width: 76)
                }
                .frame(width: 136, height: 18)

                let card = RoundedRectangle(cornerRadius: 10)
                switch mode {
                case .nothing:
                    HStack(spacing: 6) {
                        Image(systemName: "terminal.fill").foregroundStyle(LiltStyle.rest)
                        Text("Allow this command?")
                    }
                    .frame(width: 162, height: 32)
                    .background(.black, in: card)
                case .privateParts:
                    Text("Only you see this")
                        .frame(width: 162, height: 32)
                        .background(card.strokeBorder(LiltStyle.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                case .everything:
                    EmptyView()
                }
            }
            .foregroundStyle(LiltStyle.primary)
            .font(.system(size: 11, weight: .medium))
            .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: mode)
        }
        .frame(width: 300, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(description))
    }
}
