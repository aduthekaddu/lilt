import AppKit
import LiltCore
import SwiftUI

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
