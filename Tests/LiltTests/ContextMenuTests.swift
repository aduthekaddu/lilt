import AppKit
import Testing
@testable import Lilt
import LiltCore

/// The right-click menu reports tracking around its loop (`runContextMenu`), then reconciles the
/// pointer, then reports the menu closed. The stand-in loop never puts a menu on screen.
/// The panel stays off screen and is never ordered front. The island is not expanded, so no
/// outside-click monitor is installed.
@MainActor
@Suite("Right-click menu tracking")
struct ContextMenuTests {
    @Test func theMenuReportsTrackingAndRunsSettingsQuitAndHide() throws {
        let rig = try MenuRig()
        defer { rig.close() }
        let choice = rig.choice
        rig.host.runContextMenu = { menu, _, _ in
            guard let title = choice.title, let item = menu.item(withTitle: title), let action = item.action else { return }
            #expect(item.target === choice)
            #expect(NSApp.sendAction(action, to: item.target, from: item))
            if choice.exitDuring {
                rig.controller.send(.pointerExited)
                #expect(rig.controller.model.isMenuOpen)
                #expect(rig.controller.model.pointer == .outside)
            }
        }

        // The pointer moves onto a row while the menu is open. The exit is not a close.
        rig.controller.send(.pointerEntered)
        choice.marks.removeAll()
        choice.title = "Settings…"
        choice.exitDuring = true
        try rig.rightClick()
        #expect(choice.marks == ["open", "settings", "exit", "close"])
        #expect(choice.openedSettings)
        #expect(!rig.panel.passesKeys)
        #expect(!rig.controller.model.isMenuOpen)
        #expect(rig.controller.model.pointer == .outside)

        // No exit arrived during the loop. The reconcile after it supplies one, before the close.
        rig.controller.send(.pointerEntered)
        choice.marks.removeAll()
        choice.title = "Quit Lilt"
        choice.exitDuring = false
        try rig.rightClick()
        #expect(choice.marks == ["open", "quit", "exit", "close"])
        #expect(choice.quit)
        #expect(!rig.panel.passesKeys)
        #expect(!rig.controller.model.isMenuOpen)

        choice.marks.removeAll()
        choice.title = "Hide Island"
        choice.exitDuring = false
        try rig.rightClick()
        #expect(choice.marks == ["open", "hide", "close"])
        #expect(choice.hid)
        #expect(rig.controller.model.isSuppressed)
        #expect(!rig.controller.model.isMenuOpen)
        #expect(!rig.panel.passesKeys)
        #expect(!rig.panel.isVisible)
    }

    /// A file on the shelf and a text field show menus of their own, from views the island does not know.
    @Test func theIslandStaysOpenUnderAViewsOwnMenu() throws {
        let rig = try MenuRig()
        defer { rig.close() }
        rig.host.menuSource = { rig.panel }
        rig.controller.send(.command(.expand))
        rig.controller.send(.pointerEntered)
        let menu = NSMenu()
        rig.track(menu, open: true)
        #expect(rig.controller.model.isMenuOpen)
        #expect(rig.panel.passesKeys)
        // Onto a row, outside the island.
        rig.controller.send(.pointerExited)
        rig.track(NSMenu(), open: false)
        #expect(rig.controller.model.isMenuOpen)
        rig.track(menu, open: false)
        #expect(!rig.controller.model.isMenuOpen)
        #expect(!rig.panel.passesKeys)
        #expect(rig.controller.model.isExpanded)
        #expect(rig.controller.model.timers[.collapse] == nil)
    }

    @Test func aMenuInAnotherWindowLeavesTheIslandAlone() throws {
        let rig = try MenuRig()
        defer { rig.close() }
        let settings = NSWindow()
        settings.isReleasedWhenClosed = false
        rig.host.menuSource = { settings }
        rig.controller.send(.command(.expand))
        rig.track(NSMenu(), open: true)
        #expect(!rig.controller.model.isMenuOpen)
        #expect(!rig.panel.passesKeys)
    }
}

/// Off-screen island host with the same menu titles as the app. Quit's action is a stand-in,
/// so the test does not terminate the process.
@MainActor
private final class MenuRig {
    let controller: IslandController
    let panel: IslandPanel
    let host: IslandHostView
    let choice = MenuChoice()
    /// The other tests' islands listen to the usual one.
    private let menus = NotificationCenter()
    private var closed = false

    init() throws {
        _ = NSApplication.shared
        let controller = IslandController(
            notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
            behavior: IslandBehavior(haptics: false),
            motion: MotionSystem())
        let host = IslandHostView(controller: controller, actions: IslandActions(), artwork: ArtworkProvider(), menus: menus)
        let size = controller.canvasSize
        let panel = IslandPanel(frame: NSRect(x: -30000, y: -30000, width: size.width, height: size.height))
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        self.controller = controller
        self.panel = panel
        self.host = host
        host.contextMenu = menu(choice)
        choice.rig = self
        controller.onEvent = { [weak choice] event in
            switch event {
            case .menuTracking(true): choice?.marks.append("open")
            case .menuTracking(false): choice?.marks.append("close")
            case .pointerExited: choice?.marks.append("exit")
            case .pointerEntered: choice?.marks.append("enter")
            default: break
            }
        }
        let point = host.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        try #require(!host.islandRect.insetBy(dx: -1, dy: -1).contains(point))
        try #require(panel.frame.minX < -20000 && panel.frame.minY < -20000)
        try #require(!panel.isVisible)
    }

    func track(_ menu: NSMenu, open: Bool) {
        menus.post(name: open ? NSMenu.didBeginTrackingNotification : NSMenu.didEndTrackingNotification, object: menu)
    }

    func rightClick() throws {
        host.rightMouseDown(with: try rightMouseDown())
    }

    func rightMouseDown() throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 20, y: 20),
                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                      clickCount: 1, pressure: 1))
    }

    func close() {
        guard !closed else { return }
        closed = true
        controller.onEvent = nil
        controller.send(.command(.collapse))
        panel.contentView = nil
        panel.close()
    }

    private func menu(_ choice: MenuChoice) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(MenuChoice.chooseSettings), keyEquivalent: "").target = choice
        let hide = NSMenuItem(title: "Hide Island", action: #selector(MenuChoice.chooseHide(_:)), keyEquivalent: "")
        hide.target = choice
        menu.addItem(hide)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Lilt", action: #selector(MenuChoice.chooseQuit(_:)), keyEquivalent: "")
        quit.target = choice
        menu.addItem(quit)
        return menu
    }
}

/// Records each menu action. Hide applies the same suppression the app sends.
@MainActor
private final class MenuChoice: NSObject {
    weak var rig: MenuRig?
    var title: String?
    var exitDuring = false
    var marks: [String] = []
    private(set) var openedSettings = false
    private(set) var quit = false
    private(set) var hid = false

    @objc func chooseSettings() {
        openedSettings = true
        note("settings")
    }

    @objc func chooseQuit(_ sender: Any?) {
        quit = true
        note("quit")
    }

    @objc func chooseHide(_ sender: Any?) {
        hid = true
        note("hide")
        rig?.controller.send(.suppress(.userHidden, true))
    }

    private func note(_ name: String) {
        marks.append(name)
        #expect(rig?.controller.model.isMenuOpen == true)
        #expect(rig?.panel.passesKeys == true)
    }
}
