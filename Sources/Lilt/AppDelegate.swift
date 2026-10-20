import AppKit
import LiltCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences()
    private let actions = IslandActions()
    private let artwork = ArtworkProvider()
    private var controller: IslandController!
    private var window: IslandWindow!
    private var host: ActivityHost!
    private var sources: [ActivitySource] = []
    private let timers = TimerSource()
    private var commands: CommandReceiver?
    private var debug: DebugInterface?
    private var statusItem: NSStatusItem?
    private var placement: IslandPlacement?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let placement = IslandPlacement.current()
        self.placement = placement
        let notch = placement?.notch ?? .simulated(menuBarHeight: 24)
        controller = IslandController(notch: notch, behavior: preferences.behavior, motion: preferences.motion)
        window = IslandWindow(controller: controller, actions: actions, artwork: artwork)
        if let placement { window.place(placement, canvas: controller.canvasSize) }
        window.show()

        host = ActivityHost(controller: controller)
        wireActions()
        let external = ExternalActivityReceiver()
        sources = [timers, external]
        for source in sources { source.start(host) }
        commands = CommandReceiver(controller: controller, timers: timers)

        if preferences.debugInterface {
            let debug = DebugInterface(controller: controller, window: window)
            controller.onEvent = { [weak debug] event in debug?.record(event) }
            self.debug = debug
            debug.writeState()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if preferences.showMenuBarIcon { installStatusItem() }
    }

    private func wireActions() {
        actions.startTimer = { [weak self] seconds, label in self?.timers.startTimer(duration: seconds, label: label) }
        actions.toggleTimer = { [weak self] id in self?.timers.toggle(id) }
        actions.extendTimer = { [weak self] id, seconds in self?.timers.extend(id, by: seconds) }
        actions.endActivity = { [weak self] id in
            guard let self else { return }
            if self.timers.owns(id) { self.timers.cancel(id) } else { self.host.end(id) }
        }
    }

    @objc private func screensChanged() {
        guard let placement = IslandPlacement.current() else {
            controller.send(.suppress(.noDisplay, true))
            return
        }
        controller.send(.suppress(.noDisplay, false))
        controller.updateNotch(placement.notch)
        window.place(placement, canvas: controller.canvasSize)
        self.placement = placement
    }

    // MARK: - Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "Lilt")
        item.button?.image?.isTemplate = true
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Island", action: #selector(openIsland), keyEquivalent: "").target = self
        let hide = NSMenuItem(title: "Hide Island", action: #selector(toggleHidden(_:)), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Lilt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func openIsland() {
        controller.send(.command(.expand))
    }

    @objc private func toggleHidden(_ sender: NSMenuItem) {
        let hidden = !controller.model.suppressions.contains(.userHidden)
        controller.send(.suppress(.userHidden, hidden))
        sender.title = hidden ? "Show Island" : "Hide Island"
    }
}
