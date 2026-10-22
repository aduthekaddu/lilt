import AppKit
import LiltCore
import ServiceManagement
import SwiftUI

/// Reads and changes the login item. A debug launch that forces `requiresApproval` returns
/// that status and does not call the service.
@MainActor
struct LoginItemActions {
    var status: () -> LoginItemStatus
    var register: () throws -> Void
    var unregister: () throws -> Void
    var openApprovalSettings: () -> Void

    static func live(debugInterface: Bool) -> LoginItemActions {
        let arguments = CommandLine.arguments
        return LoginItemActions(
            status: {
                DebugLoginStatus.resolved(debugInterface: debugInterface, arguments: arguments) {
                    Self.mapped(SMAppService.mainApp.status)
                }
            },
            register: {
                try DebugLoginStatus.callService({ try SMAppService.mainApp.register() },
                                                 debugInterface: debugInterface, arguments: arguments)
            },
            unregister: {
                try DebugLoginStatus.callService({ try SMAppService.mainApp.unregister() },
                                                  debugInterface: debugInterface, arguments: arguments)
            },
            openApprovalSettings: { SMAppService.openSystemSettingsLoginItems() }
        )
    }

    private static func mapped(_ status: SMAppService.Status) -> LoginItemStatus {
        if status == .requiresApproval { return .requiresApproval }
        if status == .enabled { return .enabled }
        if status == .notFound { return .notFound }
        return .notRegistered
    }
}

/// The settings window. Every control writes straight to `Preferences`, which applies changes
/// to the running island at once.
///
/// The window is as tall as the tab on screen. The height is measured off the window, because a
/// reader inside the window only ever reports the window's own height and the tall tabs stayed
/// clipped. The window then follows, keeping its top edge, like a classic preferences window
/// (animated, except with Reduce Motion). A tab taller than the screen scrolls.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private var hosting: NSHostingController<SettingsView>?
    private let preferences: Preferences
    private let hudReplacement: SystemHUDReplacement
    private let loginItems: LoginItemActions
    private let selection = SettingsSelection()
    /// The content size the window is at, or animating to. Width is part of it: a height that
    /// did not change must not keep an old width.
    private var targetSize: CGSize?
    /// Cached natural heights, dropped when the pages change shape.
    private var heights: [SettingsTab: CGFloat] = [:]
    private var heightKey = ""
    private var didCenter = false
    /// Screen changes, so the window can be fitted again when it moves or the screen resizes.
    private var screenObservers: [NSObjectProtocol] = []

    init(preferences: Preferences, hudReplacement: SystemHUDReplacement) {
        self.preferences = preferences
        self.hudReplacement = hudReplacement
        self.loginItems = .live(debugInterface: preferences.debugInterface)
    }

    private static let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]

    func show() {
        // A permission granted since the window last opened takes effect now.
        hudReplacement.refresh()
        // A login item changed in System Settings since the window last opened.
        refreshLoginStatus()
        // Measured on every show, so a change of text size or screen since the last one is picked up.
        let width = SettingsWidth.measured()
        if window == nil {
            // The first tab's height, before the view exists, so the window never opens at a guess.
            remember(signature: currentSignature(), width: width)
            let hosting = NSHostingController(rootView: view(width: width))
            // The window follows the measured tab, not SwiftUI's own sizing.
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "Lilt Settings"
            window.styleMask = Self.styleMask
            window.isReleasedWhenClosed = false
            self.window = window
            self.hosting = hosting
            watchScreen(of: window)
        } else if let hosting, hosting.rootView.width != width {
            hosting.rootView = view(width: width)
        }
        refit(signature: currentSignature(), width: width, animate: false)
        if !didCenter {
            window?.center()
            didCenter = true
        }
        present()
    }

    var windowNumber: Int? { window?.windowNumber }

    private func currentSignature() -> String {
        SettingsView.layoutSignature(preferences: preferences, hud: hudReplacement, generation: selection.layoutGeneration)
    }

    /// Reads the login item and shows it. Does not register or unregister.
    func refreshLoginStatus() {
        var toggle = LaunchAtLogin(status: selection.loginStatus, error: selection.loginError)
        toggle.refresh(status: loginItems.status)
        selection.apply(toggle)
    }

    private func view(width: CGFloat) -> SettingsView {
        SettingsView(preferences: preferences, hudReplacement: hudReplacement, width: width,
                     selection: selection, loginItems: loginItems,
                     refreshLoginStatus: { [weak self] in self?.refreshLoginStatus() },
                     refit: { [weak self] signature, animate in
                         self?.refit(signature: signature, width: width, animate: animate)
                     })
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// The tallest the content can be on the window's screen, below the title bar.
    private func maximumContentHeight() -> CGFloat {
        let screen = window?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame.height ?? 800
        let probe = NSRect(x: 0, y: 0, width: 100, height: 100)
        let titleBar = NSWindow.frameRect(forContentRect: probe, styleMask: Self.styleMask).height - probe.height
        return max(240, (visible - titleBar).rounded(.down))
    }

    /// The tab's natural height, and the most of it this screen can show.
    private func remember(signature: String, width: CGFloat) {
        let key = "\(width)|\(signature)"
        if key != heightKey {
            heights.removeAll()
            heightKey = key
        }
        let tab = selection.tab
        if heights[tab] == nil {
            heights[tab] = SettingsMeasure.height(preferences: preferences, hudReplacement: hudReplacement, tab: tab,
                                                  width: width, loginError: selection.loginError,
                                                  loginStatus: selection.loginStatus, loginItems: loginItems)
        }
        selection.screenLimit = maximumContentHeight()
        selection.contentHeight = heights[tab] ?? SettingsView.initialHeight
    }

    /// The window moved to another screen, or a screen changed size. Fit again, without animation:
    /// the display change is already happening.
    private func refitToScreen() {
        guard let window, window.isVisible, let hosting else { return }
        refit(signature: currentSignature(), width: hosting.rootView.width, animate: false)
    }

    private func watchScreen(of window: NSWindow) {
        guard screenObservers.isEmpty else { return }
        let center = NotificationCenter.default
        screenObservers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refitToScreen() }
        })
        screenObservers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refitToScreen() }
        })
    }

    /// Sizes the window to the tab on screen. A grouped form's first layout runs a little tall;
    /// `SettingsMeasure` lays it out twice and keeps the settled height. A change of width resizes
    /// even when the height is the one the window already has.
    private func refit(signature: String, width: CGFloat, animate: Bool) {
        remember(signature: signature, width: width)
        guard let window else { return }
        let height = min(selection.contentHeight, selection.screenLimit).rounded(.up)
        let size = CGSize(width: width, height: height)
        let current = targetSize ?? window.contentLayoutRect.size
        guard abs(current.width - size.width) >= 0.5 || abs(current.height - size.height) >= 0.5 else {
            targetSize = size
            return
        }
        targetSize = size
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height))
        // The top edge stays put, as in a classic preferences window, unless that would leave the screen.
        // A window that has not been placed yet keeps the origin `center()` will set.
        if didCenter {
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            if let visible = window.screen?.visibleFrame, frame.minY < visible.minY { frame.origin.y = visible.minY }
        }
        let motion = animate && window.isVisible && !preferences.motion.reduceMotion
        if motion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = window.animationResizeTime(frame)
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(frame, display: true)
            }
        } else {
            window.setFrame(frame, display: true)
        }
    }

    deinit {
        for observer in screenObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

/// The natural height of one settings tab, measured on a view that is not in the window.
/// Inside the window, SwiftUI reports the window's height back, and the tall tabs stay clipped.
@MainActor
private enum SettingsMeasure {
    static func height(preferences: Preferences, hudReplacement: SystemHUDReplacement, tab: SettingsTab, width: CGFloat,
                       loginError: String?, loginStatus: LoginItemStatus, loginItems: LoginItemActions) -> CGFloat {
        // A fresh selection, so measuring one tab does not switch the window's tab. The login
        // failure and the approval line are copied across: they live on the window's selection,
        // and a new view would otherwise measure General without those rows. Refresh is a no-op
        // here, so measuring does not read the service again.
        let selection = SettingsSelection()
        selection.tab = tab
        if tab == .general {
            selection.loginError = loginError
            selection.loginStatus = loginStatus
        }
        let root = SettingsTabs(preferences: preferences, hudReplacement: hudReplacement, selection: selection,
                                loginItems: loginItems, refreshLoginStatus: {}, scrolls: false)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 2)
        host.layoutSubtreeIfNeeded()
        let first = host.fittingSize.height
        guard first > 1 else { return SettingsView.initialHeight }
        // The first pass of a grouped form is a little tall. Laying it out at that height settles it.
        host.frame.size.height = first
        host.layoutSubtreeIfNeeded()
        let settled = host.fittingSize.height
        return max(settled, 1).rounded(.up)
    }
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
    /// Which tab is on screen, and how tall that tab's content is.
    @Bindable var selection: SettingsSelection
    let loginItems: LoginItemActions
    /// Reads the login item again. Does not register or unregister.
    let refreshLoginStatus: () -> Void
    /// Asks the window to match the tab on screen. `animate` is ignored while Reduce Motion is on.
    let refit: (String, Bool) -> Void

    /// A tab taller than its screen fills the window and scrolls.
    private var scrolls: Bool { selection.contentHeight > selection.screenLimit + 0.5 }

    private var signature: String {
        Self.layoutSignature(preferences: preferences, hud: hudReplacement, generation: selection.layoutGeneration)
    }

    /// What makes a tab taller or shorter: a revealed row, a note, an error, the HUD's state.
    static func layoutSignature(preferences: Preferences, hud: SystemHUDReplacement, generation: Int) -> String {
        [
            preferences.replaceSystemHUD ? "hud" : "",
            hud.status.rawValue,
            preferences.upcomingEvents ? "events" : "",
            preferences.calendarNote ?? "",
            preferences.shortcutUnavailable ? "shortcut" : "",
            "\(generation)",
        ].joined(separator: "\n")
    }

    var body: some View {
        SettingsTabs(preferences: preferences, hudReplacement: hudReplacement, selection: selection,
                     loginItems: loginItems, refreshLoginStatus: refreshLoginStatus, scrolls: scrolls)
            .frame(width: width, height: min(selection.contentHeight, selection.screenLimit), alignment: .top)
            // Pinned to the top while the window grows or shrinks around it.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onAppear { refit(signature, false) }
            .onChange(of: selection.tab) { _, tab in
                if tab == .general { refreshLoginStatus() }
                refit(signature, true)
            }
            .onChange(of: signature) { _, new in refit(new, true) }
    }

    /// Used only when a tab has not been measured yet.
    static let initialHeight: CGFloat = 470
}

/// The seven tabs. `scrolls` fills the window so a tab taller than the screen can scroll;
/// otherwise each page is its natural height, which is what the window is measured from.
private struct SettingsTabs: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    @Bindable var selection: SettingsSelection
    let loginItems: LoginItemActions
    let refreshLoginStatus: () -> Void
    let scrolls: Bool

    var body: some View {
        TabView(selection: $selection.tab) {
            IslandSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .island, scrolls: scrolls))
            MotionSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .motion, scrolls: scrolls))
            AppearanceSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .appearance, scrolls: scrolls))
            MediaSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .nowPlaying, scrolls: scrolls))
            ActivitySettings(preferences: preferences, hudReplacement: hudReplacement)
                .modifier(SettingsPage(tab: .activities, scrolls: scrolls))
            GeneralSettings(preferences: preferences, selection: selection, loginItems: loginItems,
                            refreshLoginStatus: refreshLoginStatus)
                .modifier(SettingsPage(tab: .general, scrolls: scrolls))
            AutomationSettings()
                .modifier(SettingsPage(tab: .automation, scrolls: scrolls))
        }
    }
}

/// The tab on screen, and the height of its content. The window controller and the view share one.
@MainActor @Observable
final class SettingsSelection {
    fileprivate var tab = SettingsTab.island
    /// The tab's natural height, before the screen's limit.
    var contentHeight: CGFloat = SettingsView.initialHeight
    /// The most of that height the window's screen can show.
    var screenLimit: CGFloat = 10_000
    /// Bumped when a row appears or disappears inside a page the signature cannot see.
    var layoutGeneration = 0
    /// The "Open Lilt at login" failure. The window and the off-window measurement share it,
    /// so the window grows for that row.
    var loginError: String?
    /// The login item's last read. The approval line is part of it, so the window grows and
    /// shrinks with that row the same way it does for `loginError`.
    var loginStatus: LoginItemStatus = .notRegistered

    /// Stores a login-item read. A new error or approval line changes the window's height.
    func apply(_ toggle: LaunchAtLogin) {
        let errorChanged = loginError != toggle.error
        let approvalChanged = (loginStatus == .requiresApproval) != (toggle.status == .requiresApproval)
        loginStatus = toggle.status
        loginError = toggle.error
        if errorChanged || approvalChanged { layoutGeneration &+= 1 }
    }
}

/// One tab's page: at its natural height, or filling the window when the tab scrolls.
private struct SettingsPage: ViewModifier {
    let tab: SettingsTab
    let scrolls: Bool

    func body(content: Content) -> some View {
        Group {
            if scrolls {
                content.frame(maxHeight: .infinity, alignment: .top)
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
        .tabItem { tab.label }
        .tag(tab)
    }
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
    @Bindable var selection: SettingsSelection
    let loginItems: LoginItemActions
    let refreshLoginStatus: () -> Void

    var body: some View {
        Form {
            Section {
                // The binding setter is the user's move, and the only call that registers or
                // unregisters. It then stores the status read after that call. That write does
                // not enter this setter, so a failure's message stays up.
                Toggle("Open Lilt at login", isOn: Binding(get: { selection.loginStatus.isOn }, set: userSetLaunchAtLogin))
                if let approval = selection.loginStatus.approvalMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(approval)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Open Login Items") { loginItems.openApprovalSettings() }
                            .controlSize(.small)
                    }
                }
                if let loginError = selection.loginError {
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
                LabeledContent("Version", value: AppVersion.display(short: Self.info("CFBundleShortVersionString"),
                                                                    build: Self.info("CFBundleVersion")))
                LabeledContent("License", value: AppVersion.license)
                LabeledContent("Project") {
                    // Opens in the browser; Lilt itself never goes online.
                    Link(AppVersion.projectURL.host().map { $0 + AppVersion.projectURL.path() } ?? AppVersion.projectURL.absoluteString,
                         destination: AppVersion.projectURL)
                }
                Text("A little motion. A lot of magic.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshLoginStatus() }
    }

    /// Registers or unregisters for one user move of the switch, then stores the status read
    /// after that call.
    private func userSetLaunchAtLogin(_ wantsEnabled: Bool) {
        var toggle = LaunchAtLogin(status: selection.loginStatus, error: selection.loginError)
        toggle.userSet(wantsEnabled, register: loginItems.register, unregister: loginItems.unregister,
                       status: loginItems.status)
        selection.apply(toggle)
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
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
                ForEach(ShellLine.examples, id: \.text) { CommandRow(line: $0) }
            }
            Section {
                CommandRow(line: ShellLine.install(cliPath: cliPath))
            } header: {
                Text("Install the command")
            } footer: {
                Text("Paste it into Terminal; it asks for your password. The link points to Lilt where it is now, so move Lilt to Applications first.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

/// A command and its copy button. The command wraps only between its parts (`ShellLine`), so an
/// option is never split from its value; a part too long for a line (a path) wraps within itself.
/// The button copies exactly the command shown.
private struct CommandRow: View {
    let line: ShellLine

    private static let font = Font.system(size: 11.5, design: .monospaced)
    /// The width of a space in that font, between parts on a line.
    private static let space = (" " as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)]).width

    var body: some View {
        HStack(alignment: .center) {
            CommandFlow(spacing: Self.space) {
                ForEach(Array(line.parts.enumerated()), id: \.offset) { _, part in
                    Text(part).font(Self.font)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(line.text))
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line.text, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy")
                .accessibilityLabel(Text("Copy"))
        }
    }
}

/// Lays parts out left to right, starting a new line only between parts. A part wider than a whole
/// line gets the line to itself and wraps within it.
private struct CommandFlow: Layout {
    let spacing: CGFloat
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = placed.map { $0.frame.maxX }.max() ?? 0
        let height = placed.map { $0.frame.maxY }.max() ?? 0
        return CGSize(width: proposal.width.map { $0.isFinite ? $0 : width } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrange(width: bounds.width, subviews: subviews).map({ ($0.index, $0.frame) }) {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(index: Int, frame: CGRect)] {
        var placed: [(index: Int, frame: CGRect)] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            var origin = x == 0 ? 0 : x + spacing
            if origin > 0, origin + size.width > width {
                y += lineHeight + lineSpacing
                lineHeight = 0
                origin = 0
            }
            placed.append((index, CGRect(x: origin, y: y, width: size.width, height: size.height)))
            x = origin + size.width
            lineHeight = max(lineHeight, size.height)
        }
        return placed
    }
}
