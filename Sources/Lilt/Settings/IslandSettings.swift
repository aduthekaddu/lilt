import LiltCore
import SwiftUI

struct IslandSettings: View {
    @Bindable var preferences: Preferences
    /// Plays a cue once another palette is chosen.
    var hear: @MainActor () -> Void = { SoundEngine.shared.play(.approve) }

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
            Section {
                CapturePreview(mode: preferences.captureHiding, motion: preferences.motion)
                Picker("In pictures and calls, others see", selection: $preferences.captureHiding) {
                    Text("Lilt as it is").tag(CaptureHiding.nothing)
                    Text("Lilt without private things").tag(CaptureHiding.privateParts)
                    Text("No Lilt").tag(CaptureHiding.everything)
                }
                .item(.captureHiding)
            } header: {
                Text("Screenshots and screen sharing")
            } footer: {
                Text("Private things are agents, clips, notes, events, scripts, files and the quick line. While one shows, others see only the notch. macOS screenshots and recordings respect this. Older ways of recording, such as ffmpeg's, still see Lilt, so try your app first.")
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
    /// version does not know shows as the palette that plays, Lilt, and choosing Lilt then replaces that name.
    var palette: Binding<String> {
        Binding {
            preferences.soundPalette.rawValue
        } set: { name in
            guard name != preferences.soundPaletteName else { return }
            preferences.soundPaletteName = name
            hear()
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

/// Two moments at the notch as others get them: music in the wings, and a request.
private struct CapturePreview: View {
    let mode: CaptureHiding
    let motion: MotionSystem

    private static let notch = NotchMetrics(width: 58, height: 16, hasNotch: true)

    private var description: String {
        switch mode {
        case .nothing: "Others see the music and the request."
        case .privateParts: "Others see the music. Only you see the request."
        case .everything: "Others see only the notch. You see the music and the request."
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            display(IslandGeometry(width: 116, height: 16, topRadius: 3, bottomRadius: 7), isPrivate: false) { music }
            display(IslandGeometry(width: 178, height: 54, topRadius: 4, bottomRadius: 15), isPrivate: true) { request }
        }
        .frame(height: 84)
        .environment(\.colorScheme, .dark)
        .accessibilityElement()
        .accessibilityLabel(Text(description))
        .accessibilityAddTraits(.isImage)
    }

    /// The top of a display. What others do not get stays as an outline.
    private func display(_ geometry: IslandGeometry, isPrivate: Bool, @ViewBuilder content: () -> some View) -> some View {
        let isHidden = mode.hides(isPrivate: isPrivate), spring = motion.spring(.content), shape = IslandShape(geometry)
        return ZStack(alignment: .top) {
            PreviewWallpaper(hasShapes: false)
            menuBar
            shape.fill(.black)
                .frame(width: geometry.width, height: geometry.height)
                .opacity(isHidden ? 0 : 1)
            content()
                .frame(width: geometry.width, height: geometry.height)
                .modifier(Words(isShown: !isHidden, swap: motion.pageSwap))
            ZStack(alignment: .top) {
                shape.fill(.black.opacity(0.14))
                // Its upper edge is the display's.
                shape.stroke(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 3])).offset(y: -1)
                if !isPrivate { content().opacity(0.5) }
            }
            .frame(width: geometry.width, height: geometry.height)
            .opacity(isHidden ? 1 : 0)
            IslandShape(IslandGeometry(width: Self.notch.width, height: Self.notch.height, topRadius: 2, bottomRadius: 5)).fill(.black)
                .frame(width: Self.notch.width, height: Self.notch.height)
            Text("Only you see this")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 0.5)
                .frame(height: 38)
                .padding(.top, Self.notch.height)
                .modifier(Words(isShown: isHidden, swap: motion.pageSwap))
        }
        .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: isHidden)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// Words leave before others come to the same place.
    private struct Words: ViewModifier {
        let isShown: Bool
        let swap: ContentSwap

        func body(content: Content) -> some View {
            content.opacity(isShown ? 1 : 0)
                .animation(isShown ? .easeOut(duration: swap.enter).delay(swap.exit) : .easeOut(duration: swap.exit), value: isShown)
        }
    }

    private var menuBar: some View {
        HStack(spacing: 5) {
            Circle().frame(width: 5, height: 5)
            ForEach([16, 11], id: \.self) { Capsule().frame(width: $0, height: 3) }
            Spacer()
            ForEach([5, 5, 15], id: \.self) { Capsule().frame(width: $0, height: 3) }
        }
        .foregroundStyle(.white.opacity(0.55))
        .padding(.horizontal, 9)
        .frame(height: Self.notch.height)
        .background(.white.opacity(0.12))
    }

    private var music: some View {
        HStack(alignment: .center, spacing: 1.5) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(LinearGradient(colors: [Self.cover, Color(red: 0.42, green: 0.2, blue: 0.5)], startPoint: .top, endPoint: .bottom))
                .frame(width: 10, height: 10)
            Spacer()
            ForEach(Array([4, 8, 5, 9].enumerated()), id: \.offset) { Capsule().fill(Self.cover).frame(width: 1.5, height: $0.element) }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.notch.height)
    }
    private static let cover = Color(red: 0.98, green: 0.45, blue: 0.56)

    private var request: some View {
        HStack(spacing: 7) {
            Image(systemName: "terminal.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(LiltStyle.timer)
            VStack(alignment: .leading, spacing: 1) {
                Text("Run the tests?").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(LiltStyle.primary)
                Text("swift test").font(.system(size: 8, design: .monospaced)).foregroundStyle(LiltStyle.secondary)
            }
            Spacer(minLength: 0)
            Text("Allow").font(.system(size: 9, weight: .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 8).frame(height: 16)
                .background(.white, in: Capsule())
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 38)
        .padding(.top, Self.notch.height - 1)
    }
}
