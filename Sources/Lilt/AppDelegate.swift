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
    private lazy var nowPlaying = NowPlayingSource(artwork: artwork)
    private let power = PowerMonitor()
    private lazy var battery = BatterySource(monitor: power, peekDuration: preferences.behavior.peekDuration)
    private let volume = VolumeSource()
    private let brightness = BrightnessSource()
    private let hudReplacement = SystemHUDReplacement()
    private let shelf = ShelfSource()
    private let dragWatcher = DragWatcher()
    private let tray = FloatingTray()
    private var commands: CommandReceiver?
    private var debug: DebugInterface?
    private var statusItem: NSStatusItem?
    private var placement: IslandPlacement?
    private lazy var settings = SettingsWindowController(preferences: preferences, hudReplacement: hudReplacement)
    private lazy var fullscreen = FullscreenWatcher { [weak self] in
        guard let placement = self?.placement else { return nil }
        return (placement.screenFrame, CGFloat(placement.notch.height))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PartialArchiveLedger.shared.removeLeftovers()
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
        sources = [timers, external, nowPlaying, battery, volume, brightness, shelf]
        for source in sources { source.start(host) }
        power.onChange = { [weak self] previous, current in
            self?.battery.powerChanged(from: previous, to: current)
            self?.updateVisualizerMode()
        }
        power.start()
        updateVisualizerMode()
        wireHUDReplacement()
        commands = CommandReceiver(controller: controller, timers: timers)
        commands?.openSettings = { [weak self] in self?.settings.show() }
        window.host.contextMenu = makeIslandMenu()
        fullscreen.onChange = { [weak self] isFullscreen in self?.controller.send(.suppress(.fullscreen, isFullscreen)) }
        if preferences.hideInFullscreen { fullscreen.start() }
        preferences.onChange = { [weak self] in self?.applyPreferences() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

        if preferences.debugInterface {
            controller.state.reportsMorphFrames = true
            let debug = DebugInterface(controller: controller, window: window)
            debug.simulatePower = { [weak self] reading in self?.power.simulate(reading) }
            debug.sendMedia = { [weak self] command in self?.nowPlaying.send(command) }
            controller.onEvent = { [weak debug] event in debug?.record(event) }
            self.debug = debug
            debug.writeState()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if preferences.showMenuBarIcon { installStatusItem() }
        wireDragWatcher()
    }

    /// Drags of files from other apps: a shake summons the tray, and coming near the notch
    /// opens the drop zone before the drag reaches the top edge, where macOS would open
    /// Mission Control. While the watcher follows a drag it, not the island's own drag exit,
    /// decides when the drag has left; without its events the island behaves as before.
    private func wireDragWatcher() {
        tray.keep = { [weak self] urls in self?.shelf.add(urls) ?? false }
        tray.motion = { [weak self] in self?.preferences.motion ?? MotionSystem() }
        dragWatcher.dropZone = { [weak self] in
            guard let self, self.placement != nil else { return nil }
            let frame = self.window.panel.frame
            return self.controller.layout.dropZoneFrame(centerX: frame.midX, top: frame.maxY)
        }
        dragWatcher.onShake = { [weak self] point in self?.tray.show(at: point) }
        dragWatcher.onApproach = { [weak self] near in self?.controller.send(near ? .dragEntered : .dragExited) }
        dragWatcher.onSessionEnded = { [weak self] in
            self?.controller.send(.dragEnded)
            self?.tray.dragEnded()
        }
        window.host.dragExitIsWatched = { [weak self] in self?.dragWatcher.decidesDragExit ?? false }
        dragWatcher.options = preferences.dragOptions
        dragWatcher.start()
    }

    /// The opt-in key tap. While it runs, volume and brightness keys change the levels here and
    /// only Lilt's HUD appears. A key Lilt cannot answer visibly (island open or hidden, no
    /// adjustable output, no built-in display, a system shortcut) goes to the system, and so
    /// does one whose change fails.
    private func wireHUDReplacement() {
        let tap = hudReplacement.tap
        // What the tap and its queue may take, cached here on the main thread so neither ever
        // asks the island or a device.
        tap.updateEligibility {
            $0.hudVisible = controller.model.showsHUD
            $0.volume = volume.controls.volume
            $0.mute = volume.controls.mute
            $0.brightness = brightness.isAvailable
        }
        controller.onModelChange = { model in
            let visible = model.showsHUD
            tap.updateEligibility { if $0.hudVisible != visible { $0.hudVisible = visible } }
        }
        volume.onControlsChange = { controls in
            tap.updateEligibility {
                $0.volume = controls.volume
                $0.mute = controls.mute
            }
        }
        brightness.onAvailabilityChange = { available in tap.updateEligibility { $0.brightness = available } }
        // Device work runs on the tap's worker queue; HUDs come back here in order.
        let keys = LevelKeys()
        tap.apply = { key, steps in keys.press(key, steps: steps) }
        tap.showHUD = { [weak self] hud in self?.host.hud(hud) }
        hudReplacement.setWanted(preferences.replaceSystemHUD)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationActivated),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// Returning from System Settings activates Lilt (its settings window), so a new grant is seen here.
    @objc private func applicationActivated() {
        hudReplacement.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // A Compress copy still being written to another volume must not outlive the app.
        PartialArchiveLedger.shared.removeLive()
    }

    private func wireActions() {
        actions.startTimer = { [weak self] seconds, label in self?.timers.startTimer(duration: seconds, label: label) }
        actions.toggleTimer = { [weak self] id in self?.timers.toggle(id) }
        actions.extendTimer = { [weak self] id, seconds in self?.timers.extend(id, by: seconds) }
        actions.media = { [weak self] command in self?.nowPlaying.send(command) }
        actions.removeShelfItem = { [weak self] path in self?.shelf.remove(path) }
        actions.clearShelf = { [weak self] in self?.shelf.clear() }
        actions.revalidateShelf = { [weak self] in self?.shelf.revalidate() }
        window.host.onDrop = { [weak self] urls in self?.shelf.add(urls) ?? false }
        actions.showPageMenu = { [weak self] pages, current in self?.window.host.showPageMenu(pages, current: current) }
        actions.endActivity = { [weak self] id in
            guard let self else { return }
            if self.timers.owns(id) { self.timers.cancel(id) } else { self.host.end(id) }
        }
    }

    private func applyPreferences() {
        controller.send(.setBehavior(preferences.behavior))
        window.host.behaviorChanged()
        controller.updateMotion(preferences.motion)
        updateVisualizerMode()
        if preferences.showMenuBarIcon, statusItem == nil {
            installStatusItem()
        } else if !preferences.showMenuBarIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        if preferences.hideInFullscreen { fullscreen.start() } else { fullscreen.stop() }
        dragWatcher.options = preferences.dragOptions
        if !preferences.shakeForTray { tray.hide() }
        if preferences.replaceSystemHUD != hudReplacement.isWanted { hudReplacement.setWanted(preferences.replaceSystemHUD) }
    }

    @objc private func accessibilityChanged() {
        controller.updateMotion(preferences.motion)
        controller.state.highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        updateVisualizerMode()
    }

    private func makeIslandMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        let hide = NSMenuItem(title: "Hide Island", action: #selector(toggleHidden(_:)), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Lilt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @objc private func openSettings() {
        settings.show()
    }

    /// "auto" keeps the bars moving at ~15 fps on power and holds them still in Low Power Mode.
    /// Reduce Motion, Lilt's own or the system's, always holds them still.
    private func updateVisualizerMode() {
        let mode: VisualizerMode
        switch preferences.visualizer {
        case _ where preferences.motion.reduceMotion: mode = .still
        case "smooth": mode = .smooth
        case "ticked": mode = .ticked
        case "still": mode = .still
        default: mode = power.snapshot?.isLowPowerMode == true ? .still : .ticked
        }
        if controller.state.visualizerMode != mode { controller.state.visualizerMode = mode }
    }

    @objc private func screensChanged() {
        brightness.refreshAvailability()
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
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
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
