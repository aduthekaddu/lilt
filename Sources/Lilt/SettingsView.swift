import AppKit
import LiltCore
import ServiceManagement
import SwiftUI

/// The settings window. Every control writes straight to `Preferences`, which applies changes
/// to the running island at once.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private var hosting: NSHostingController<SettingsView>?
    private let preferences: Preferences
    private let hudReplacement: SystemHUDReplacement

    init(preferences: Preferences, hudReplacement: SystemHUDReplacement) {
        self.preferences = preferences
        self.hudReplacement = hudReplacement
    }

    func show() {
        // A permission granted since the window last opened takes effect now.
        hudReplacement.refresh()
        // Measured on every show, so a change of text size since the last one is picked up.
        let width = SettingsWidth.measured()
        if let window, let hosting {
            if hosting.rootView.width != width {
                hosting.rootView = SettingsView(preferences: preferences, hudReplacement: hudReplacement, width: width)
                window.setContentSize(NSSize(width: width, height: SettingsView.height))
            }
        } else {
            let hosting = NSHostingController(rootView: SettingsView(preferences: preferences, hudReplacement: hudReplacement, width: width))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Lilt Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: width, height: SettingsView.height))
            window.center()
            self.window = window
            self.hosting = hosting
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var windowNumber: Int? { window?.windowNumber }
}

/// How wide the settings window is: wide enough for the tab row with every title in full, and
/// never narrower than the 560 pt the pages were laid out for (at 560 pt the row cut "Now
/// Playing" to "Now Playi…").
///
/// Two measurements are taken and the larger wins, because neither is enough alone:
/// - the label estimate (each title's width in the system font, plus fixed room per tab and at the
///   row's ends) is what showed every label in full on a real Mac, since SwiftUI's tab row needs
///   more room than AppKit's controls report; but it is a fixed formula and knows nothing of
///   the control's own metrics;
/// - the AppKit measurement (the fitting width of a tab view and of a segmented control with
///   the same titles at the tab view's control size and font) follows the system's text and
///   control settings, so the window still grows if those need more than the estimate allows,
///   but on its own it came out too narrow.
@MainActor
enum SettingsWidth {
    static let minimum: CGFloat = 560
    /// Room on each side between the window's edge and the tab row in the AppKit measurement.
    static let margin: CGFloat = 20
    /// Room each tab adds around its title in the label estimate, and the row's end margins, both
    /// generous so the last title is never cut.
    static let perTab: CGFloat = 26
    static let rowMargins: CGFloat = 40

    static func measured() -> CGFloat {
        max(minimum, labelEstimate(), appKitMeasurement()).rounded(.up)
    }

    /// The titles at the system font size, plus room around each and at the row's ends.
    private static func labelEstimate() -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let titles = SettingsTab.allCases.map { ($0.title as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
        return titles.reduce(0, +) + CGFloat(titles.count) * perTab + rowMargins
    }

    /// The fitting widths of the controls the tab row resembles, with the same seven titles: a
    /// tab view's minimum size, and a segmented control at the tab view's control size and font.
    private static func appKitMeasurement() -> CGFloat {
        let titles = SettingsTab.allCases.map(\.title)
        let tabs = NSTabView()
        for title in titles {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            tabs.addTabViewItem(item)
        }
        let row = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: nil, action: nil)
        row.controlSize = tabs.controlSize
        row.font = tabs.font
        return max(row.fittingSize.width, tabs.minimumSize.width) + 2 * margin
    }
}

struct SettingsView: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    /// From `SettingsWidth.measured()`.
    let width: CGFloat

    var body: some View {
        TabView {
            IslandSettings(preferences: preferences)
                .tabItem { SettingsTab.island.label }
            MotionSettings(preferences: preferences)
                .tabItem { SettingsTab.motion.label }
            AppearanceSettings(preferences: preferences)
                .tabItem { SettingsTab.appearance.label }
            MediaSettings(preferences: preferences)
                .tabItem { SettingsTab.nowPlaying.label }
            ActivitySettings(preferences: preferences, hudReplacement: hudReplacement)
                .tabItem { SettingsTab.activities.label }
            GeneralSettings(preferences: preferences)
                .tabItem { SettingsTab.general.label }
            AutomationSettings()
                .tabItem { SettingsTab.automation.label }
        }
        .frame(width: width, height: Self.height)
    }

    static let height: CGFloat = 470
}

/// The settings tabs, in order. Their titles also decide the window's width (`SettingsWidth`).
private enum SettingsTab: CaseIterable {
    case island, motion, appearance, nowPlaying, activities, general, automation

    var title: String {
        switch self {
        case .island: "Island"
        case .motion: "Motion"
        case .appearance: "Appearance"
        case .nowPlaying: "Now Playing"
        case .activities: "Activities"
        case .general: "General"
        case .automation: "Automation"
        }
    }

    var symbol: String {
        switch self {
        case .island: "capsule.fill"
        case .motion: "wind"
        case .appearance: "paintpalette"
        case .nowPlaying: "music.note"
        case .activities: "square.stack.3d.up.fill"
        case .general: "gearshape"
        case .automation: "terminal"
        }
    }

    var label: Label<Text, Image> { Label(title, systemImage: symbol) }
}

private struct IslandSettings: View {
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
                Toggle("Swipe sideways to change pages", isOn: $preferences.swipeBetweenPages)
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
                // A cancelled sleep throws; stop there rather than toggle once more.
                do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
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

private struct AppearanceSettings: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                // Glass needs macOS 26; before that, black is the only surface and there is nothing to choose.
                if SurfaceStyle.glassAvailable {
                    Picker("Surface", selection: $preferences.surfaceStyle) {
                        Text("Black").tag(SurfaceStyle.black.rawValue)
                        Text("Glass").tag(SurfaceStyle.glass.rawValue)
                    }
                    .pickerStyle(.segmented)
                }
                Picker("Open size", selection: $preferences.openSizeName) {
                    Text("Compact").tag(OpenSize.compact.rawValue)
                    Text("Standard").tag(OpenSize.standard.rawValue)
                    Text("Large").tag(OpenSize.large.rawValue)
                }
                .pickerStyle(.segmented)
            } footer: {
                if SurfaceStyle.glassAvailable {
                    Text("Glass shows only while the island is open. Beside the notch it stays black, and so does the closed island.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("Accent", selection: $preferences.accentMode) {
                    Text("Match the artwork").tag(AccentMode.artwork.rawValue)
                    Text("Fixed color").tag(AccentMode.fixed.rawValue)
                }
                ColorPicker("Color", selection: accentColor, supportsOpacity: false)
                    .disabled(preferences.accentMode != AccentMode.fixed.rawValue)
            } footer: {
                Text("The accent tints the visualizer bars, progress and the timer ring.")
                    .foregroundStyle(.secondary)
            }
            Section("Preview") {
                AppearancePreview(surface: preferences.surface, accent: preferences.fixedAccent.map { LiltStyle.accent($0) },
                                  openSize: preferences.openSize)
                    .frame(height: 124)
                    .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }

    /// The fixed accent, stored as hex. Colours from the picker are converted to sRGB first.
    private var accentColor: Binding<Color> {
        Binding {
            LiltStyle.accent(ActivityColor(hex: preferences.accentHex))
        } set: { color in
            guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let hex = ActivityColor(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent)).hex
            if hex != preferences.accentHex { preferences.accentHex = hex }
        }
    }
}

/// A miniature open island in the chosen surface, accent and size, over a busy wallpaper so
/// glass reads as glass. It draws with the island's own `IslandSurface`, and never animates.
private struct AppearancePreview: View {
    let surface: SurfaceStyle
    /// The fixed accent, or nil to show a tint as if taken from the cover.
    let accent: Color?
    let openSize: OpenSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let coverTint = Color(red: 0.98, green: 0.45, blue: 0.56)

    var body: some View {
        let notch = NotchMetrics(width: 64, height: 12, hasNotch: true)
        let geometry = IslandGeometry(width: openSize.scale(176), height: openSize.scale(80), topRadius: 5, bottomRadius: 18, shadow: 1)
        let tint = accent ?? Self.coverTint
        ZStack(alignment: .top) {
            wallpaper
            IslandSurface(geometry: geometry, notchHeight: notch.height, glass: surface == .glass && !reduceTransparency,
                          glassMounted: true, open: true, dormant: false, highContrast: false)
            content(tint: tint)
                .padding(.top, notch.height + 6)
                .padding(.horizontal, 14)
                .frame(width: geometry.width, height: geometry.height, alignment: .top)
            // The hardware notch.
            Rectangle().fill(Color.black).frame(width: notch.width, height: notch.height)
        }
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(Text("Preview of the open island"))
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.32, green: 0.36, blue: 0.62), Color(red: 0.62, green: 0.4, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 1, green: 0.85, blue: 0.5)).frame(width: 70).offset(x: -70, y: 30)
            Circle().fill(Color(red: 0.45, green: 0.85, blue: 0.95)).frame(width: 54).offset(x: 80, y: -6)
            Capsule().fill(Color.white.opacity(0.85)).frame(width: 120, height: 10).offset(x: 10, y: 44)
        }
    }

    private func content(tint: Color) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LinearGradient(colors: [Self.coverTint, Color(red: 0.42, green: 0.2, blue: 0.5)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Song Title").font(.system(size: 9, weight: .semibold)).foregroundStyle(LiltStyle.primary)
                    Text("Artist").font(.system(size: 8, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                }
                Spacer(minLength: 4)
                HStack(spacing: 1.5) {
                    ForEach([5.0, 9, 6, 8], id: \.self) { height in
                        Capsule().fill(tint).frame(width: 2, height: height)
                    }
                }
            }
            HStack(spacing: 8) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LiltStyle.track)
                        Capsule().fill(tint).frame(width: proxy.size.width * 0.6)
                    }
                }
                .frame(height: 3)
                ProgressRing(progress: 0.7, color: tint, lineWidth: 2).frame(width: 12, height: 12)
            }
        }
        .lineLimit(1)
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

private struct ActivitySettings: View {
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
            Section {
                Picker("Open and close the island", selection: $preferences.shortcutName) {
                    ForEach(IslandShortcut.allCases, id: \.self) { shortcut in Text(shortcut.title).tag(shortcut.rawValue) }
                }
            } header: {
                Text("Keyboard shortcut")
            } footer: {
                Text(preferences.shortcutUnavailable
                     ? "Another app already uses this shortcut. Choose a different one."
                     : "Works from any app, with no permission needed. It does nothing while the island is hidden.")
                    .foregroundStyle(.secondary)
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
