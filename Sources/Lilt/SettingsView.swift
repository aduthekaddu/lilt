import AppKit
import LiltCore
import ServiceManagement
import SwiftUI

/// The settings window. Every control writes straight to `Preferences`, which applies changes
/// to the running island at once.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let preferences: Preferences
    private let hudReplacement: SystemHUDReplacement

    init(preferences: Preferences, hudReplacement: SystemHUDReplacement) {
        self.preferences = preferences
        self.hudReplacement = hudReplacement
    }

    func show() {
        // A permission granted since the window last opened takes effect now.
        hudReplacement.refresh()
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(preferences: preferences, hudReplacement: hudReplacement))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Lilt Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 560, height: 470))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var windowNumber: Int? { window?.windowNumber }
}

struct SettingsView: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement

    var body: some View {
        TabView {
            IslandSettings(preferences: preferences, hudReplacement: hudReplacement)
                .tabItem { Label("Island", systemImage: "capsule.fill") }
            MotionSettings(preferences: preferences)
                .tabItem { Label("Motion", systemImage: "wind") }
            MediaSettings(preferences: preferences)
                .tabItem { Label("Now Playing", systemImage: "music.note") }
            GeneralSettings(preferences: preferences)
                .tabItem { Label("General", systemImage: "gearshape") }
            AutomationSettings()
                .tabItem { Label("Automation", systemImage: "terminal") }
        }
        .frame(width: 560, height: 470)
    }
}

private struct IslandSettings: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement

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
            Section {
                Toggle("Replace the system volume and brightness HUD", isOn: $preferences.replaceSystemHUD)
                if preferences.replaceSystemHUD {
                    HUDReplacementStatus(replacement: hudReplacement)
                }
            } header: {
                Text("Volume and brightness")
            } footer: {
                Text("Lilt answers the volume and brightness keys itself, so only its HUD appears. This needs the Accessibility permission; without it, the system's HUD appears beside Lilt's.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

private struct MotionSettings: View {
    @Bindable var preferences: Preferences

    private var motion: MotionSystem { preferences.motion }

    var body: some View {
        Form {
            Section {
                Picker("Character", selection: $preferences.motionPresetName) {
                    ForEach(MotionPreset.all, id: \.name) { preset in Text(preset.name).tag(preset.name) }
                }
                .pickerStyle(.segmented)
                Toggle("Reduce motion", isOn: $preferences.reduceMotion)
            } footer: {
                Text("Gentle settles softly, Lively bounces a little more. Closing never bounces.")
                    .foregroundStyle(.secondary)
            }
            Section("Preview") {
                HStack(alignment: .center, spacing: 18) {
                    MotionPreview(motion: motion)
                        .frame(width: 230, height: 110)
                    VStack(alignment: .leading, spacing: 10) {
                        SpringReadout(name: "Open", spring: motion.spring(.open))
                        SpringReadout(name: "Close", spring: motion.spring(.close))
                        SpringReadout(name: "HUD", spring: motion.spring(.hud))
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }
}

/// A miniature island that keeps opening and closing with the chosen springs.
private struct MotionPreview: View {
    let motion: MotionSystem
    @LocalState private var open = false

    var body: some View {
        let notch = NotchMetrics(width: 64, height: 12, hasNotch: true)
        let geometry = open
            ? IslandGeometry(width: 190, height: 82, topRadius: 5, bottomRadius: 18)
            : IslandGeometry(width: 104, height: 12, topRadius: 3, bottomRadius: 6)
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.32, green: 0.36, blue: 0.62), Color(red: 0.62, green: 0.4, blue: 0.5)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            IslandShape(geometry).fill(Color.black)
            Rectangle().fill(Color.black).frame(width: notch.width, height: notch.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: motion) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.4))
                let spring = motion.spring(open ? .close : .open)
                withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) { open.toggle() }
            }
        }
    }
}

private struct SpringReadout: View {
    let name: String
    let spring: SpringSpec

    var body: some View {
        HStack(spacing: 10) {
            SpringCurve(spring: spring).frame(width: 54, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12, weight: .semibold))
                Text(String(format: "%.0f%% overshoot · settles in %.2f s", spring.overshoot * 100, spring.settlingTime()))
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// The spring's step response over its first 0.8 s.
private struct SpringCurve: View {
    let spring: SpringSpec

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let samples = 60
            for i in 0...samples {
                let t = Double(i) / Double(samples) * 0.8
                let y = spring.value(at: t)
                let point = CGPoint(x: size.width * CGFloat(i) / CGFloat(samples), y: size.height * (1 - CGFloat(y) / 1.15))
                i == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            let target = size.height * (1 - 1 / 1.15)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: target)); $0.addLine(to: CGPoint(x: size.width, y: target)) },
                           with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        }
    }
}

private struct MediaSettings: View {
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

private struct GeneralSettings: View {
    @Bindable var preferences: Preferences
    @LocalState private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @LocalState private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open Lilt at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Show the menu bar icon", isOn: $preferences.showMenuBarIcon)
            } footer: {
                Text("Without the menu bar icon, right-click the island for settings.").foregroundStyle(.secondary)
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
                Text("A little motion. A lot of magic. Open source.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AutomationSettings: View {
    private var cliPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/lilt").path }

    var body: some View {
        Form {
            Section("Live activities from scripts") {
                Text("Any script can put a live activity in the island with the bundled `lilt` command. Nothing is loaded into Lilt; requests are validated and rate-limited.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                CommandRow(command: "lilt activity start build --title \"Building\" --symbol hammer.fill --progress 0.4")
                CommandRow(command: "lilt activity end build")
                CommandRow(command: "lilt timer 25m Focus")
            }
            Section("Install the command") {
                CommandRow(command: "ln -s \"\(cliPath)\" /usr/local/bin/lilt")
            }
        }
        .formStyle(.grouped)
    }
}

private struct CommandRow: View {
    let command: String

    var body: some View {
        HStack {
            Text(command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).lineLimit(2)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy")
        }
    }
}
