import AppKit
import CoreAudio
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
    /// What the volume and brightness listeners observe, for the key tap's pending writes.
    private let keyObservations = ObservationInbox()
    private lazy var volume = VolumeSource(observations: keyObservations)
    private lazy var brightness = BrightnessSource(observations: keyObservations)
    private let hudReplacement = SystemHUDReplacement()
    private let shelf = ShelfSource()
    private let drives = DriveSource()
    private lazy var audioOutput = AudioOutputSource(peekDuration: preferences.behavior.peekDuration)
    private let calendar = CalendarSource()
    /// Sources a setting can turn off, and which of them are running.
    private var running: Set<ObjectIdentifier> = []
    /// The upcoming-events setting as last applied, so access is asked for only when it turns on.
    private var upcomingEventsApplied = false
    private let dragWatcher = DragWatcher()
    private let tray = FloatingTray()
    private let hotKey = GlobalHotKey()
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
        controller = IslandController(notch: notch, behavior: preferences.behavior, motion: preferences.motion,
                                      openSize: preferences.openSize)
        controller.updateAppearance(surface: preferences.surface, accent: preferences.fixedAccent)
        window = IslandWindow(controller: controller, actions: actions, artwork: artwork)
        if let placement { window.place(placement, canvas: controller.canvasSize) }
        window.show()

        host = ActivityHost(controller: controller)
        wireActions()
        let external = ExternalActivityReceiver()
        sources = [timers, external, nowPlaying, battery, shelf, calendar]
        for source in sources { source.start(host) }
        applySourcePreferences(atLaunch: true)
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
            debug.mediaHelper = { [weak self] in self?.nowPlaying.reportingHelper }
            debug.hudReplacement = { [weak self] in
                guard let self else { return (status: "off", owners: nil) }
                return (status: self.hudReplacement.status.rawValue, owners: self.hudReplacement.tap.keyOwners())
            }
            debug.audioOutput = { [weak self] in self?.audioOutput.debugJSON() ?? [:] }
            controller.onEvent = { [weak debug] event in debug?.record(event) }
            self.debug = debug
            debug.writeState()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if preferences.showMenuBarIcon { installStatusItem() }
        wireDragWatcher()
        hotKey.onPress = { [weak self] in
            guard let self, !self.controller.model.isSuppressed else { return }
            self.controller.send(.command(.toggle))
        }
        updateHotKey()
    }

    private func updateHotKey() {
        hotKey.set(preferences.shortcut)
        let unavailable = preferences.shortcut != .none && !hotKey.isRegistered
        if preferences.shortcutUnavailable != unavailable { preferences.shortcutUnavailable = unavailable }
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

    /// The opt-in key tap. While it runs, volume and brightness keys change the levels on the tap's
    /// thread and only Lilt's HUD appears, in the closed island or the open island's header. A key
    /// of a control that is macOS's (its HUD switch off, the island hidden, no adjustable output
    /// or built-in display, macOS had it within the last second, or a latch) goes to the system,
    /// and so does a system shortcut or a press of which nothing could be submitted.
    private func wireHUDReplacement() {
        let tap = hudReplacement.tap
        tap.brightnessPasses = brightness.keyPasses
        tap.observations = keyObservations
        // What the tap's thread needs, as the main thread knows it, so it never asks the island
        // or looks up the output device. Switching a HUD off stops its source, which then reports
        // no output or display, so those keys are macOS's.
        tap.updateSnapshot {
            $0.hudVisible = controller.model.showsHUD
            $0.setOutput(volume.keyOutput, now: MediaKeyTap.now)
            $0.brightnessDisplay = brightness.keyDisplay
        }
        controller.onModelChange = { model in
            let visible = model.showsHUD
            tap.updateSnapshot { if $0.hudVisible != visible { $0.hudVisible = visible } }
        }
        volume.onKeyOutputChange = { output in tap.updateSnapshot { $0.setOutput(output, now: MediaKeyTap.now) } }
        brightness.onKeyDisplayChange = { display in tap.updateSnapshot { $0.brightnessDisplay = display } }
        // Changes are applied on the tap's thread, inside its callback; HUDs come back here in order.
        tap.showHUD = { [weak self] hud in self?.host.hud(hud) }
        hudReplacement.setWanted(wantsHUDReplacement)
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
        // A timer started from the open island takes the user to its page at once, as its page
        // button would; the island is open, so it does not peek. `lilt timer` still peeks.
        actions.startTimer = { [weak self] seconds, label in
            guard let self, let id = self.timers.startTimer(duration: seconds, label: label) else { return }
            self.controller.send(.selectPage(.activity(id)))
        }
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
            if self.timers.owns(id) {
                self.timers.cancel(id)
            } else if let source = self.host.activity(id)?.source, let handler = self.actionHandlers[source] {
                handler.dismiss(id)
            } else {
                self.host.end(id)
            }
        }
        actions.performAction = { [weak self] id, action in
            guard let self, let target = ActivityActionRouting.resolve(activity: id, action: action, in: self.controller.model.activities)
            else { return }
            self.actionHandlers[target.source]?.perform(target.action.id, on: target.activity)
        }
        actions.showOutputMenu = { [weak self] in self?.showOutputMenu() }
    }

    /// Sources whose activities offer actions, by the `source` their activities carry.
    private var actionHandlers: [String: ActionHandling] {
        [DriveSource.source: drives, CalendarSource.source: calendar]
    }

    /// Starts or stops each source a setting controls, and passes on the rest. Safe to repeat.
    private func applySourcePreferences(atLaunch: Bool = false) {
        setRunning(volume, preferences.volumeHUD)
        setRunning(brightness, preferences.brightnessHUD)
        setRunning(drives, preferences.drives)
        setRunning(audioOutput, preferences.audioOutputChanges)
        nowPlaying.peeksOnTrackChange = preferences.nowPlayingPeeks
        battery.isEnabled = preferences.batteryMoments
        timers.playsSound = preferences.timerSound

        let wantsEvents = preferences.upcomingEvents
        guard wantsEvents != upcomingEventsApplied else { return }
        upcomingEventsApplied = wantsEvents
        guard wantsEvents else {
            calendar.stop()
            return
        }
        // Only the user turning it on may ask; at launch it starts only if access was already granted.
        calendar.enable(mayAsk: !atLaunch) { [weak self] access in
            guard let self else { return }
            let note: String? = switch access {
            case .granted: nil
            case .notDetermined: "Turn this on again to allow calendar access."
            case .denied: "Lilt can't read your calendars. Allow it in System Settings › Privacy & Security › Calendars."
            case .unavailable: "This build can't ask for calendar access. Use the app bundle from make app."
            }
            self.preferences.calendarNote = note
            guard access != .granted else { return }
            // Nothing started; show the switch as off so turning it on asks again.
            self.upcomingEventsApplied = false
            if self.preferences.upcomingEvents { self.preferences.upcomingEvents = false }
        }
    }

    private func setRunning(_ source: ActivitySource, _ on: Bool) {
        let key = ObjectIdentifier(source)
        if on, !running.contains(key) {
            running.insert(key)
            source.start(host)
        } else if !on, running.contains(key) {
            running.remove(key)
            source.stop()
        }
    }

    /// The output devices, with the current one checked. Choosing one makes it the default
    /// after the menu closes, so the write is not inside menu tracking.
    private func showOutputMenu() {
        let current = AudioDevices.defaultOutput()
        let menu = OutputDeviceMenu()
        for device in AudioDevices.outputs() {
            let item = NSMenuItem(title: device.name, action: #selector(OutputDeviceMenu.choose(_:)), keyEquivalent: "")
            item.target = menu
            item.tag = Int(device.id)
            item.representedObject = NSNumber(value: device.id)
            item.isEnabled = true
            item.image = NSImage(systemSymbolName: AudioOutputChange.symbol(transport: device.transport, name: device.name),
                                 accessibilityDescription: nil)
            item.state = device.id == current ? .on : .off
            menu.addItem(item)
        }
        window.host.popUp(menu, keeping: menu) { [weak self] picked in
            guard let chosen = menu.choice(itemWasChosen: picked) else {
                self?.audioOutput.noteDismissedMenu()
                return
            }
            self?.audioOutput.select(chosen)
        }
    }

    private func applyPreferences() {
        applySourcePreferences()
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
        controller.updateAppearance(surface: preferences.surface, accent: preferences.fixedAccent)
        controller.updateOpenSize(preferences.openSize)
        updateHotKey()
        if wantsHUDReplacement != hudReplacement.isWanted { hudReplacement.setWanted(wantsHUDReplacement) }
    }

    /// The tap runs only if it could take some key: with both HUD switches off there is nothing
    /// for it to answer, so it is not installed at all. Each switch also gates its own keys,
    /// through the source's reported controls or availability (false while stopped).
    private var wantsHUDReplacement: Bool {
        preferences.replaceSystemHUD && (preferences.volumeHUD || preferences.brightnessHUD)
    }

    @objc private func accessibilityChanged() {
        controller.updateMotion(preferences.motion)
        controller.state.highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        controller.updateReduceTransparency(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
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

/// The output menu. The island panel does not activate the app, and `sendAction` can then drop
/// the item's action, so the choice is also recorded here, where tracking calls in directly.
private final class OutputDeviceMenu: NSMenu, NSMenuDelegate {
    private(set) var chosen: AudioObjectID?
    private var highlighted: NSMenuItem?

    override init(title: String) {
        super.init(title: title)
        autoenablesItems = false
        delegate = self
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        autoenablesItems = false
        delegate = self
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        if let item { highlighted = item }
    }

    override func performActionForItem(at index: Int) {
        if let item = item(at: index) { remember(item) }
        super.performActionForItem(at: index)
    }

    @objc func choose(_ sender: NSMenuItem) {
        remember(sender)
    }

    /// The item tracking selected, or the item left highlighted when the menu reports a selection.
    func choice(itemWasChosen: Bool) -> AudioObjectID? {
        if let chosen { return chosen }
        guard itemWasChosen, let highlighted else { return nil }
        remember(highlighted)
        return chosen
    }

    private func remember(_ item: NSMenuItem) {
        if let number = item.representedObject as? NSNumber {
            let id = AudioObjectID(number.uint32Value)
            if id != 0 {
                chosen = id
                return
            }
        }
        guard item.tag > 0 else { return }
        chosen = AudioObjectID(item.tag)
    }
}
