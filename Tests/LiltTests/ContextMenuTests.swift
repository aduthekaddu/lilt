import AppKit
import ObjectiveC
import Testing
@testable import Lilt
import LiltCore

/// The right-click menu reports tracking around `NSMenu.popUpContextMenu`, then reconciles the
/// pointer, then reports the menu closed. The stand-in loop never puts a menu on screen.
/// The panel stays off screen and is never ordered front. The island is not expanded, so no
/// outside-click monitor is installed.
@MainActor
@Suite("Right-click menu tracking")
struct ContextMenuTests {
    @Test func theMenuReportsTrackingAndRunsSettingsQuitAndHide() throws {
        let rig = try MenuRig()
        defer { rig.close() }
        let shield = MenuLoopShield()
        let choice = rig.choice
        try #require(shield.install { menu, _, _ in
            guard let title = choice.title, let item = menu.item(withTitle: title), let action = item.action else { return }
            #expect(item.target === choice)
            #expect(NSApp.sendAction(action, to: item.target, from: item))
            if choice.exitDuring {
                rig.controller.send(.pointerExited)
                #expect(rig.controller.model.isMenuOpen)
                #expect(rig.controller.model.pointer == .outside)
            }
        })
        defer { shield.restore() }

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

    /// A file on the shelf has a menu of its own, which SwiftUI opens from the hosted view.
    @Test func theIslandStaysOpenUnderAHostedViewsMenu() throws {
        let rig = try MenuRig()
        defer { rig.close() }
        let event = try rig.rightMouseDown()
        rig.controller.send(.command(.expand))
        rig.controller.send(.pointerEntered)
        rig.host.focusTarget.willOpenMenu(NSMenu(), with: event)
        #expect(rig.controller.model.isMenuOpen)
        #expect(rig.panel.passesKeys)
        // Onto a row, outside the island.
        rig.controller.send(.pointerExited)
        rig.host.focusTarget.didCloseMenu(NSMenu(), with: nil)
        #expect(!rig.controller.model.isMenuOpen)
        #expect(!rig.panel.passesKeys)
        #expect(rig.controller.model.isExpanded)
        #expect(rig.controller.model.timers[.collapse] == nil)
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
    private var closed = false

    init() throws {
        _ = NSApplication.shared
        let controller = IslandController(
            notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
            behavior: IslandBehavior(haptics: false),
            motion: MotionSystem())
        let host = IslandHostView(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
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

/// Replaces the context-menu loop for one test. Restores it afterwards, including on failure.
private final class MenuLoopShield {
    private var original: IMP?
    private var swapped: IMP?
    private let selector = #selector(NSMenu.popUpContextMenu(_:with:for:))

    func install(_ run: @escaping (NSMenu, NSEvent, NSView) -> Void) -> Bool {
        guard let method = class_getClassMethod(NSMenu.self, selector) else { return false }
        let block: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, menu, event, view in
            run(menu, event, view)
        }
        let imp = imp_implementationWithBlock(block)
        original = method_getImplementation(method)
        method_setImplementation(method, imp)
        swapped = imp
        return true
    }

    func restore() {
        guard let method = class_getClassMethod(NSMenu.self, selector),
              let original, let swapped, method_getImplementation(method) == swapped else { return }
        method_setImplementation(method, original)
        imp_removeBlock(swapped)
        self.original = nil
        self.swapped = nil
    }
}
