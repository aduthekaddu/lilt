import AppKit
import CoreAudio
import LiltCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let preferences = Preferences()
    private let actions = IslandActions()
    private let artwork = ArtworkProvider()
    private lazy var memory = MemoryTrimmer(caches: [artwork.trim, FileIconCache.shared.trim, ShelfThumbnails.shared.trim])
    private let companion = CompanionModel()
    private var controller: IslandController!
    private var window: IslandWindow!
    private var pieces: PieceController!
    private var host: ActivityHost!
    private lazy var parts = PartSources { [unowned self] in sources(of: $0) }
    private let timers = TimerSource()
    private lazy var nowPlaying = NowPlayingSource(artwork: artwork, lyrics: LyricsSource(look: LyricsLibrary(server: preferences.lyricsServer).look))
    private let power = PowerMonitor()
    private lazy var battery = BatterySource(monitor: power, peekDuration: preferences.behavior.peekDuration)
    /// What the volume and brightness listeners observe, for the key tap's pending writes.
    private let keyObservations = ObservationInbox()
    private lazy var volume = VolumeSource(observations: keyObservations)
    private lazy var brightness = BrightnessSource(observations: keyObservations)
    private let hudReplacement = SystemHUDReplacement()
    private let shelf = ShelfSource(captures: ClipboardShelf.cacheDirectory)
    private let fileWork = FileWorkSource()
    private let clipboard = ClipboardSource()
    private let vitals = VitalsMonitor()
    private let vitalsPage = VitalsSource()
    private lazy var heat = HeatSource(stays: preferences.behavior.peekDuration)
    private let keepAwake = KeepAwakeSource()
    private let drives = DriveSource()
    private lazy var audioOutput = AudioOutputSource(peekDuration: preferences.behavior.peekDuration)
    private let calendar = CalendarSource()
    private let questions = QuestionSource()
    private let external = ExternalActivityReceiver()
    private let agents = AgentSource()
    private let welcome = WelcomeSource()
    /// Tracks expanded transitions so clipboard captures freshly copied content on open.
    private var wasExpanded = false
    /// The upcoming-events setting as last applied, so access is asked for only when it turns on.
    private var upcomingEventsApplied = false
    private let dragWatcher = DragWatcher()
    private let tray = FloatingTray()
    private let passingWindows = PassingWindows()
    private let hotKeys = HotKeys()
    /// What the quick line does.
    private var line: QuickLineSource!
    private let sleep = SleepWatcher()
    private var commands: CommandReceiver?
    private var debug: DebugInterface?
    private var statusItem: NSStatusItem?
    private var placement: IslandPlacement?
    /// Tells when VoiceOver is turned on or off.
    private var voiceOver: NSKeyValueObservation?
    /// Whether macOS lets Lilt hear other apps, for the live bars and the mixer.
    private let soundLeave = SoundLeave()
    private lazy var soundListener = SoundListener.make(soundLeave)
    private lazy var mixer = MixerDesk.make(soundLeave)
    private lazy var mixerPage = MixerSource(desk: mixer)
    /// The choice of bars as last applied, so macOS asks the user as they choose the live ones.
    private var visualizerApplied: String?
    private lazy var settings = SettingsWindowController(preferences: preferences, hudReplacement: hudReplacement,
                                                             mediaBridge: nowPlaying.status, hotKeys: hotKeys)
    private lazy var fullscreen = FullscreenWatcher { [weak self] in
        guard let placement = self?.placement else { return nil }
        return (placement.screenFrame, CGFloat(placement.notch.height))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await PartialArchiveLedger.shared.removeLeftovers() }
        let placement = IslandPlacement.current()
        self.placement = placement
        let notch = placement?.notch ?? .simulated(menuBarHeight: 24)
        controller = IslandController(notch: notch, behavior: preferences.behavior, motion: preferences.motion,
                                      openSize: preferences.openSize)
        syncSoundEngine()
        syncCompanion()
        controller.onSound = { SoundEngine.shared.play($0) }
        companion.onSound = { SoundEngine.shared.play($0) }
        controller.updateAppearance(surface: preferences.surface, accent: preferences.fixedAccent, ambientGlow: preferences.ambientGlow)
        window = IslandWindow(controller: controller, actions: actions, artwork: artwork, companion: companion)
        if let placement { window.place(placement, canvas: controller.canvasSize) }
        window.onSeenChange = { [weak self] in if let self { self.lookAtPages(of: self.controller.model) } }
        hideFromCaptures()
        window.show()
        pieces = PieceController(controller: controller, actions: actions, artwork: artwork)
        wirePieces()

        host = ActivityHost(controller: controller)
        controller.state.vitals = vitals
        controller.state.mixer = mixer
        wireActions()
        welcome.opensOnHover = { [preferences] in preferences.expandOnHover }
        welcome.shortcut = { [preferences] in preferences.shortcuts[.island]?.title }
        welcome.takesFiles = { [preferences] in preferences[.shelf] }
        let landingFolders = [.downloadsDirectory, .desktopDirectory].flatMap { FileManager.default.urls(for: $0, in: .userDomainMask) }
        if let place = InstallPlace.toLeave(app: Bundle.main.bundleURL, landingFolders: landingFolders) {
            welcome.asksToMove = { [preferences] in !preferences.saidToLeave(place) }
            welcome.saidToMove = { [preferences] in preferences.storeSaidToLeave(place) }
        }
        welcome.start(host)
        applySourcePreferences(atLaunch: true)
        power.onChange = { [weak self] previous, current in
            self?.battery.powerChanged(from: previous, to: current)
            self?.updateVisualizerMode()
        }
        power.onLowPowerModeChange = { [weak self] in
            self?.updateVisualizerMode()
            self?.updateCompanionContext()
            self?.updateProgressLine()
            if let self { self.clipboard.setLowPowerMode(self.power.isLowPowerMode) }
        }
        power.start()
        clipboard.setLowPowerMode(power.isLowPowerMode)
        updateProgressLine()
        updateVisualizerMode()
        updateCompanionContext()
        wireHUDReplacement()
        commands = CommandReceiver(controller: controller, timers: timers)
        commands?.openSettings = { [weak self] in self?.settings.show() }
        commands?.openClipboard = { [weak self] in
            guard let self else { return }
            self.clipboard.refreshNow()
            self.controller.send(.command(.expand))
            self.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
        }
        commands?.isOn = { [preferences] in preferences[$0] }
        commands?.checkHealth = { [weak self] answer in
            // The media helper is the one part that can hang without anybody noticing, so it is asked first.
            self?.nowPlaying.check { if let self { answer(self.health) } }
        }
        commands?.setCaptureHiding = { [preferences] in preferences.captureHiding = $0 }
        commands?.keepAwake = { [weak self] arg in
            guard let self else { return .accepted() }
            switch arg {
            case nil:
                self.keepAwake.toggle()
            case "off":
                self.keepAwake.stopAwake()
            case "indefinite":
                self.keepAwake.startAwake(duration: nil)
            case let value?:
                guard let seconds = TimeInterval(value), seconds >= 1, seconds <= KeepAwakeLedger.maximumDuration else {
                    return .refused(reason: "awake duration must be from 1 second to 24 hours, indefinite, or off")
                }
                self.keepAwake.startAwake(duration: seconds)
            }
            return .accepted()
        }
        window.host.contextMenu = makeIslandMenu()
        fullscreen.onChange = { [weak self] isFullscreen in self?.controller.send(.suppress(.fullscreen, isFullscreen)) }
        if preferences.hideInFullscreen { fullscreen.start() }
        preferences.onChange = { [weak self] in self?.applyPreferences() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.controller.send(.setBehavior(self.preferences.behavior))
            }
        }

        if preferences.debugInterface {
            controller.state.reportsMorphFrames = true
            let debug = DebugInterface(controller: controller, window: window)
            debug.simulatePower = { [weak self] reading in self?.power.simulate(reading) }
            debug.trim = { [weak self] in self?.memory.trim() }
            debug.sendMedia = { [weak self] command in self?.nowPlaying.send(command) }
            debug.mediaHelper = { [weak self] in self?.nowPlaying.reportingHelper }
            debug.hudReplacement = { [weak self] in
                guard let self else { return (status: "off", owners: nil) }
                return (status: self.hudReplacement.status.rawValue, owners: self.hudReplacement.tap.keyOwners())
            }
            controller.onEvent = { [weak debug] event in debug?.record(event) }
            self.debug = debug
            debug.writeState()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        sleep.onRest = { [weak self] in self?.rest() }
        sleep.onRecover = { [weak self] in self?.recover() }
        sleep.start()
        if preferences.showMenuBarIcon { installStatusItem() }
        wireDragWatcher()
        hotKeys.onPress = { [weak self] in self?.pressed($0) }
        hotKeys.set(preferences.shortcuts)
        settings.quickLine = line
        settings.state.soundLeave = soundLeave
        settings.state.listenAgain = { [weak self] in self?.soundListener?.ask() }
        if preferences.isFirstLaunch {
            preferences.welcomeStarted()
            welcome.show()
        } else {
            welcome.showMoveNote()
        }
    }

    /// Keeps files dropped on the island or on the tray, and says so when some did not fit. Returns the ones it kept.
    @discardableResult
    private func keep(_ urls: [URL]) -> [URL] {
        let kept = shelf.add(urls)
        // Of a drop larger than the shelf, the newest files stay.
        if kept.count < min(urls.filter(\.isFileURL).count, ShelfContent.maximumItems) {
            warn("The shelf is full", "What was pasted there stays until you take it off.")
        }
        guard !kept.isEmpty else { return [] }
        welcome.send(.fileLanded)
        companion.fileDropped()
        return kept
    }

    /// In the island, as a drive that did not eject says why.
    private func warn(_ title: String, _ reason: String, source: String = Activity.fullShelfSource) {
        let content = GenericContent(title: title, subtitle: reason, symbol: "exclamationmark.triangle.fill",
                                     accent: ActivityColor(red: 1.0, green: 0.62, blue: 0.04))
        host.upsert(Activity(id: ActivityID(source), source: source, priority: .active, content: .generic(content),
                             startedAt: Date(), expiresAt: Date() + 6), alert: true)
    }

    /// The keys of one of the user's shortcuts, in any app. They say why when there is nothing to go to.
    private func pressed(_ action: ShortcutAction) {
        guard !controller.model.isSuppressed else { return }
        if let part = action.part, !preferences[part] {
            return warn("\(part.title) is off", "Turn it on in Settings › Toolbox.", source: Activity.noticeSource)
        }
        switch action {
        case .island:
            controller.send(.shortcut)
            welcome.send(.shortcutPressed)
        case .line:
            controller.send(.lineShortcut)
            // The first letter may follow at once, so the field is there before the next key.
            window.host.layoutSubtreeIfNeeded()
        case .nowPlaying: go(to: NowPlayingSource.activityID, orSay: "Nothing is playing", "Its page is there as soon as something does.")
        case .agents: go(to: AgentLedger.activityID, orSay: "No agent is at work", "Its page is there as soon as one starts.")
        case .shelf: go(to: IslandModel.shelfID, orSay: "The shelf is empty", "Drag a file to the island to keep it there.")
        case .clipboard: showClipboard(.history)
        case .notes: showClipboard(.scratchpad)
        case .vitals: controller.send(.pageShortcut(.activity(IslandModel.vitalsID)))
        case .stayAwake: keepAwake.toggle()
        }
    }

    private func go(to activity: ActivityID, orSay title: String, _ reason: String) {
        guard controller.model.activities[activity] != nil else { return warn(title, reason, source: Activity.noticeSource) }
        if !pieces.show(activity) { controller.send(.pageShortcut(.activity(activity))) }
    }

    /// The history and the notes share a page. The keys of the one lead there from the other.
    private func showClipboard(_ mode: ClipboardViewMode) {
        clipboard.refreshNow()
        let isOther = clipboard.content.mode != mode
        if isOther { clipboard.setMode(mode) }
        controller.send(.pageShortcut(.activity(IslandModel.clipboardID), closes: !isOther))
    }

    /// Pastes files, images, or text snippets from the clipboard straight onto the shelf.
    private func pasteToShelf() -> Bool {
        guard preferences[.shelf] else { return false }
        let urls = ClipboardShelf.urlsFromPasteboard()
        guard !keep(urls).isEmpty else { return false }
        controller.send(.selectPage(.activity(IslandModel.shelfID)))
        SoundEngine.shared.play(.drop)
        return true
    }

    /// Drags of files from other apps: a shake or a held key summons the tray, and coming near the notch
    /// opens the drop zone before the drag reaches the top edge, where macOS would open
    /// Mission Control. While the watcher follows a drag it, not the island's own drag exit,
    /// decides when the drag has left; without its events the island behaves as before.
    private func wireDragWatcher() {
        tray.keep = { [weak self] urls in self?.keep(urls) ?? [] }
        tray.transform = { [weak self] kind, urls, whenDone in self?.fileWork.begin(kind, urls, whenDone: whenDone) }
        tray.motion = { [weak self] in self?.preferences.motion ?? MotionSystem() }
        tray.look = { [weak self] in
            guard let self else { return FloatingTray.Look() }
            return FloatingTray.Look(
                usesGlass: self.controller.state.usesGlass,
                ambientGlow: self.preferences.ambientGlow,
                accent: self.preferences.fixedAccent,
                companionSkin: self.preferences.showCompanion ? self.companion.skin : nil
            )
        }
        dragWatcher.dropZone = { [weak self] in
            guard let self, self.placement != nil else { return nil }
            let frame = self.window.panel.frame
            return self.controller.layout.dropZoneFrame(centerX: frame.midX, top: frame.maxY)
        }
        dragWatcher.onSummonTray = { [weak self] point in self?.tray.show(at: point) }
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
        controller.onModelChange = { [weak self] model in
            self?.pieces.sync(model)
            let visible = model.showsHUD
            tap.updateSnapshot { if $0.hudVisible != visible { $0.hudVisible = visible } }
            if let self {
                if model.isExpanded && !self.wasExpanded {
                    self.clipboard.refreshNow()
                }
                self.lookAtPages(of: model)
                self.wasExpanded = model.isExpanded
                self.memory.look(at: model)
                self.updateCompanionContext(model: model)
            }
        }
        // The timers of the last launch are there by now, and those that floated do so again.
        pieces.sync(controller.model)
        volume.onKeyOutputChange = { output in tap.updateSnapshot { $0.setOutput(output, now: MediaKeyTap.now) } }
        brightness.onKeyDisplayChange = { display in tap.updateSnapshot { $0.brightnessDisplay = display } }
        // Changes are applied on the tap's thread, inside its callback; HUDs come back here in order.
        tap.showHUD = { [weak self] hud in self?.host.hud(hud) }
        hudReplacement.setWanted(wantsHUDReplacement, mayAsk: false)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationActivated),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// What works only while somebody looks at its page: open, in front, and not covered or behind the lock screen.
    private func lookAtPages(of model: IslandModel) {
        let isSeen = window.isSeen
        nowPlaying.lyrics?.handle(.page(isSeen: isSeen && model.showsPage(of: NowPlayingSource.activityID)))
        vitals.setWatching(isSeen && model.showsPage(of: IslandModel.vitalsID))
        mixer.setWatching(isSeen && model.showsPage(of: IslandModel.mixerID))
    }

    /// Returning from System Settings activates Lilt, so a new Accessibility grant and a login
    /// item changed outside Lilt are both seen here. The login read does not register anything.
    @objc private func applicationActivated() {
        hudReplacement.refresh()
        settings.refreshLoginStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        line?.shutdown()
        agents.stop()
        agents.music.goOn()
        clipboard.stop()
        keepAwake.stop()
        fileWork.stop()
        StagingFolders.shared.removeAll()
        PartialArchiveLedger.shared.removeLive()
    }

    private func wireActions() {
        line = QuickLineSource(line: actions.line, host: host, reach: .init(
            timers: timers, keepAwake: keepAwake, clipboard: clipboard,
            send: { [weak self] in self?.controller.send($0) },
            model: { [weak self] in self?.controller.model ?? IslandModel() },
            media: { [weak self] in self?.nowPlaying.send($0) },
            openSettings: { [weak self] in self?.settings.show() }))
        // A timer started from the open island takes the user to its page at once, as its page
        // button would; the island is open, so it does not peek. `lilt timer` still peeks.
        actions.startTimer = { [weak self] seconds, label in
            guard let self, let id = self.timers.startTimer(duration: seconds, label: label) else { return }
            self.controller.send(.selectPage(.activity(id)))
        }
        actions.startFocus = { [weak self] session in
            guard let self, let id = self.timers.startFocus(session) else { return }
            self.controller.send(.selectPage(.activity(id)))
        }
        actions.advanceFocus = { [weak self] id in
            guard let self else { return }
            let piece = self.pieces.entry(of: id)
            guard let next = self.timers.advanceFocus(id), !self.pieces.pass(to: next, from: piece) else { return }
            self.controller.send(.selectPage(.activity(next)))
        }
        timers.onFocusCompleted = { [weak self] in
            self?.companion.agentFinished()
        }
        actions.toggleKeepAwake = { [weak self] in self?.keepAwake.toggle() }
        actions.startKeepAwake = { [weak self] duration in self?.keepAwake.startAwake(duration: duration) }
        keepAwake.onActiveChange = { [weak self] active in
            self?.controller.state.isKeepAwakeActive = active
        }
        // One with something to look at takes the user to its page, as a timer does.
        actions.transformShelfItems = { [weak self] kind, urls in
            guard let self else { return }
            // A clip's menu offers it too.
            guard self.preferences[.shelf] else { return self.warn("Shelf is off", "Turn it on in Settings › Toolbox.") }
            guard let work = self.fileWork.begin(kind, urls), kind.hasPage else { return }
            self.controller.send(.selectPage(.activity(work.activityID)))
        }
        actions.viewFileWork = { [weak self] id, isViewed in self?.fileWork.viewed(id, isViewed) }
        actions.resizeFile = { [weak self] id, bytes in self?.fileWork.resize(id, to: bytes) }
        fileWork.keep = { [weak self] urls in self?.keep(urls) ?? [] }
        fileWork.takeOffShelf = { [weak self] paths in self?.shelf.remove(paths) }
        fileWork.onCopy = { [weak self] in self?.clipboard.refreshNow() }
        fileWork.onQuietResult = { SoundEngine.shared.play(.drop) }
        // Back to the shelf, where it was started and where what it made is.
        fileWork.onEnd = { [weak self] id in
            guard let self, self.controller.model.expansion.page == .activity(id), self.host.activity(IslandModel.shelfID) != nil else { return }
            self.controller.send(.selectPage(.activity(IslandModel.shelfID)))
        }
        actions.toggleTimer = { [weak self] id in self?.timers.toggle(id) }
        actions.extendTimer = { [weak self] id, seconds in self?.timers.extend(id, by: seconds) }
        actions.renameTimer = { [weak self] id, name in self?.timers.rename(id, to: name) }
        actions.undoTimer = { [weak self] in self?.timers.undo() }
        actions.media = { [weak self] command in self?.nowPlaying.send(command) }
        actions.lyricsServer = preferences.lyricsServer.host() ?? "a server"
        actions.lyrics = { [weak self] input in
            // The permission is a setting, and comes back from there.
            if case .allowed(let allowed) = input { self?.preferences.looksUpLyrics = allowed } else { self?.nowPlaying.lyrics?.handle(input) }
        }
        actions.openShelfItem = { NSWorkspace.shared.open($0.url) }
        actions.showShelfItemInFinder = { NSWorkspace.shared.activateFileViewerSelecting([$0.url]) }
        actions.removeShelfItems = { [weak self] paths in self?.shelf.remove(paths) }
        actions.clearShelf = { [weak self] in self?.shelf.clear() }
        actions.undoShelf = { [weak self] in self?.shelf.undo() }
        actions.revalidateShelf = { [weak self] in self?.shelf.revalidate() }
        actions.copyClipboardItem = { [weak self] id in self?.clipboard.copy(id) ?? false }
        actions.togglePinClipboardItem = { [weak self] id in self?.clipboard.togglePin(id) }
        actions.removeClipboardItem = { [weak self] id in self?.clipboard.remove(id) }
        actions.clearClipboard = { [weak self] in self?.clipboard.clearUnpinned() }
        actions.undoClipboard = { [weak self] in self?.clipboard.undo() }
        actions.toggleClipboardStack = { [weak self] id in self?.clipboard.toggleStack(id) }
        actions.popClipboardStack = { [weak self] in self?.clipboard.popStack() }
        actions.setClipboardMode = { [weak self] mode in self?.clipboard.setMode(mode) }
        actions.showClipboard = { [weak self] mode in
            self?.clipboard.setMode(mode)
            self?.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
        }
        actions.openSettings = { [weak self] in self?.settings.show() }
        actions.movePage = { [preferences] in preferences.toolbox.move($0, behind: $1, shown: $2) }
        actions.tick = { [preferences] in
            if preferences.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        actions.updateScratchpad = { [weak self] text in self?.clipboard.updateScratchpad(text) }
        actions.clearScratchpad = { [weak self] in self?.clipboard.clearScratchpad() }
        actions.undoScratchpad = { [weak self] in self?.clipboard.undoScratchpad() }
        actions.copyScratchpad = { [weak self] in self?.clipboard.copyScratchpad() }
        window.host.onDrop = { [weak self] urls in self?.keep(urls).isEmpty == false }
        window.onPaste = { [weak self] in self?.pasteToShelf() ?? false }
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
            guard let self, let target = ActivityActionRouting.resolve(self.controller.model.shown(id, offering: action), action: action)
            else { return }
            self.actionHandlers[target.source]?.perform(target.action.id, on: target.activity)
        }
        controller.onAction = { [weak self] id, action in self?.actions.performAction(id, action) }
        controller.onResize = { [weak self] id, bytes in self?.actions.resizeFile(id, bytes) }
        controller.onMediaSkip = { [weak self] next in self?.nowPlaying.send(next ? .next : .previous) }
        actions.showOutputMenu = { [weak self] in self?.showOutputMenu() }
        actions.openApp = { bundleID in
            AppJump.activate(bundleID)
        }
        actions.tellAgent = { [weak self] remark, agent, asked in self?.agents.say(remark, to: agent, answering: asked) }
        actions.takeBackWords = { [weak self] agent in self?.agents.unsay(agent) }
        actions.openFile = { path, line, place in if !EditorJump.open(path, line: line, near: place) { NSSound.beep() } }
        actions.showFile = { path in NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        actions.copyText = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        actions.showUse = { use in
            let app = use.isApp ? NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == use.id && $0.activationPolicy == .regular } : nil
            AppJump.activate(app?.bundleIdentifier ?? "com.apple.ActivityMonitor")
        }
        agents.onSound = { SoundEngine.shared.play($0) }
        agents.music.send = { [weak self] in self?.nowPlaying.send($0) }
        nowPlaying.onReport = { [weak self] in self?.agents.musicChanged($0) }
        calendar.onEvents = { [weak self] in self?.controller.send(.agenda($0)) }
        agents.onCompanionEvent = { [weak self] event in
            switch event {
            case .agentFinished: self?.companion.agentFinished()
            case .agentFailed: self?.companion.agentFailed()
            default: break
            }
        }
    }

    /// Sources whose activities offer actions, by the `source` their activities carry.
    private var actionHandlers: [String: ActionHandling] {
        [
            KeepAwakeLedger.source: keepAwake,
            DriveSource.source: drives,
            CalendarSource.source: calendar,
            QuestionRequest.source: questions,
            AgentSource.source: agents,
            WelcomeStep.source: welcome,
            QuickLineSource.source: line,
            FileWork.source: fileWork,
        ]
    }

    /// What runs while a part is on.
    private func sources(of part: LiltPart) -> [ActivitySource] {
        switch part {
        case .nowPlaying: [nowPlaying]
        case .timers: [timers]
        case .agents: [agents]
        // It needs the user's permission first (`applySourcePreferences`).
        case .calendar: []
        case .scripts: [external, questions]
        case .stayAwake: [keepAwake]
        case .shelf: [shelf, fileWork]
        case .clipboard: [clipboard]
        case .vitals: [vitalsPage]
        case .mixer: [mixerPage]
        case .battery: [battery]
        case .heat: [heat]
        case .drives: [drives]
        case .audioOutput: [audioOutput]
        case .volume: [volume]
        case .brightness: [brightness]
        }
    }

    /// Starts and stops the parts as the toolbox says, and passes on the settings of each. Safe to repeat.
    private func applySourcePreferences(atLaunch: Bool = false) {
        nowPlaying.peeksOnTrackChange = preferences.nowPlayingPeeks
        nowPlaying.lyrics?.handle(.allowed(preferences.looksUpLyrics))
        nowPlaying.rules = NowPlayingRules(ignored: Set(preferences.ignoredPlayers), pausedLinger: preferences.pausedLinger)
        // A timer that ended while Lilt was closed finishes, with its sound, as the source starts.
        timers.playsSound = preferences.timerSound
        keepAwake.playsSound = preferences.timerSound
        parts.follow(preferences.toolbox, host: host)
        power.watchesBattery = preferences[.battery]

        let wantsEvents = preferences[.calendar]
        guard wantsEvents != upcomingEventsApplied else { return }
        upcomingEventsApplied = wantsEvents
        guard wantsEvents else {
            calendar.stop()
            return
        }
        // Only the user turning it on may ask; at launch it starts only if access was already granted.
        calendar.start(host)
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
            if self.preferences[.calendar] { self.preferences[.calendar] = false }
        }
    }

    /// Output devices that can become the default, with the current one checked, and the way to the mixer.
    /// Choosing a device makes it the default.
    private func showOutputMenu() {
        let target = OutputMenuTarget { [weak self] id in self?.audioOutput.select(id) }
        let menu = NSMenu()
        for choice in AudioDevices.outputs() {
            let device = choice.device
            let item = NSMenuItem(title: device.name, action: #selector(OutputMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = target
            item.tag = Int(device.id)
            item.image = NSImage(systemSymbolName: AudioOutputChange.symbol(transport: device.transport, name: device.name),
                                 accessibilityDescription: nil)
            item.state = choice.checked ? .on : .off
            menu.addItem(item)
        }
        if preferences[.mixer], !controller.model.showsPage(of: IslandModel.mixerID) {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Volume of Each App…", action: #selector(showMixer), keyEquivalent: "").target = self
        }
        window.host.popUp(menu, keeping: target)
    }

    @objc private func showMixer() { controller.send(.selectPage(.activity(IslandModel.mixerID))) }

    private func hideFromCaptures() {
        tray.captureHiding = preferences.captureHiding
        passingWindows.mode = preferences.captureHiding
    }

    private func applyPreferences() {
        // Before the sources: a part that is turned on finds the island ready for it.
        hideFromCaptures()
        controller.send(.setBehavior(preferences.behavior))
        applySourcePreferences()
        window.host.behaviorChanged()
        controller.updateMotion(preferences.motion)
        syncSoundEngine()
        syncCompanion()
        updateVisualizerMode()
        if preferences.showMenuBarIcon, statusItem == nil {
            installStatusItem()
        } else if !preferences.showMenuBarIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        if preferences.hideInFullscreen { fullscreen.start() } else { fullscreen.stop() }
        dragWatcher.options = preferences.dragOptions
        if !preferences.dragOptions.opensTray { tray.hide() }
        controller.updateAppearance(surface: preferences.surface, accent: preferences.fixedAccent, ambientGlow: preferences.ambientGlow)
        controller.updateOpenSize(preferences.openSize)
        updateProgressLine()
        hotKeys.set(preferences.shortcuts)
        welcome.settingsChanged()
        if wantsHUDReplacement != hudReplacement.isWanted { hudReplacement.setWanted(wantsHUDReplacement, mayAsk: true) }
    }

    /// The tap runs only if it could take some key: with both HUD switches off there is nothing
    /// for it to answer, so it is not installed at all. Each switch also gates its own keys,
    /// through the source's reported controls or availability (false while stopped).
    private var wantsHUDReplacement: Bool {
        preferences.replaceSystemHUD && (preferences[.volume] || preferences[.brightness])
    }

    @objc private func accessibilityChanged() {
        preferences.macReducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        controller.updateMotion(preferences.motion)
        controller.state.highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        controller.updateReduceTransparency(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        updateVisualizerMode()
    }

    private func wirePieces() {
        pieces.islandFrame = { [weak self] in self.flatMap { $0.placement == nil ? nil : $0.window.panel.frame } }
        window.host.onPress = { [weak self] id, click in self?.pieces.pressed(id, click: click) }
        window.host.onFloat = { [weak self] id in
            if let id { self?.pieces.float(id) } else { self?.pieces.dockAll() }
        }
        controller.onPieceAlert = { [weak self] id, kind in self?.pieces.alert(id, kind) }
    }

    @objc private func floatActivity(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { pieces.float(ActivityID(id)) }
    }

    @objc private func dockPieces() { pieces.dockAll() }

    private func makeIslandMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "", action: #selector(floatActivity(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Put All Back in the Notch", action: #selector(dockPieces), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Arrange Pages…", action: #selector(arrangePages), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Hide This Page", action: #selector(hidePage(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide Island", action: #selector(toggleHidden(_:)), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        menu.addItem(withTitle: "", action: #selector(ignorePlayer(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Lilt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    /// Another app may have begun to play while the menu was open, so it is the one the menu named.
    @objc private func ignorePlayer(_ item: NSMenuItem) {
        if let bundleID = item.representedObject as? String { preferences.ignorePlayer(bundleID) }
    }

    @objc func openSettings() {
        settings.show()
    }

    @objc private func arrangePages() {
        settings.show(.toolbox)
    }

    /// The page the menu was opened on, whatever the island shows by now.
    @objc private func hidePage(_ item: NSMenuItem) {
        if let page = item.representedObject as? PageKind { preferences.toolbox.setHidden(page, true) }
    }

    private func syncSoundEngine() {
        SoundEngine.shared.enabled = preferences.soundsEnabled
        SoundEngine.shared.uiSoundsEnabled = preferences.uiSoundsEnabled
        SoundEngine.shared.volume = Float(preferences.soundVolume)
        agents.tunes.volume = Float(preferences.soundVolume)
        agents.tuneRules = AgentTuneRules(isOn: preferences.soundsEnabled, playsWhenDone: preferences.playsTurns)
    }

    private func syncCompanion() {
        controller.state.showsCompanion = preferences.showCompanion
        companion.skin = CompanionSkin(rawValue: preferences.companionSkin) ?? .obsidian
        companion.tracksPointer = preferences.companionTracksPointer
        companion.hapticsEnabled = preferences.haptics
    }

    private func updateCompanionContext(model: IslandModel? = nil) {
        let current = model ?? controller.model
        let isPlayingMusic = current.activities.ranked.contains {
            if case .nowPlaying(let np) = $0.content { return np.isPlaying }
            return false
        }
        let hasWaitingAgent = current.activities.ranked.contains {
            if case .agents(let board) = $0.content { return board.waiting > 0 }
            return false
        }
        let hasWorkingAgent = current.activities.ranked.contains {
            if case .agents(let board) = $0.content { return board.busy > 0 }
            return false
        }
        companion.updateContext(CompanionContext(
            isDraggingFiles: current.isDragging,
            hasWaitingAgent: hasWaitingAgent,
            hasWorkingAgent: hasWorkingAgent,
            isPlayingMusic: isPlayingMusic,
            isHovering: current.pointer != .outside,
            isLowPowerMode: power.isLowPowerMode
        ))
    }

    /// It would only show the time passing, which is no reason to draw once a second on a low battery.
    private func updateProgressLine() {
        controller.updateProgressLine(preferences.progressLine && !power.isLowPowerMode)
        pieces.showsProgress = !power.isLowPowerMode
    }

    /// "auto" keeps the bars moving at ~24 fps on power and holds them still in Low Power Mode, and "live" ones too.
    /// Reduce Motion, Lilt's own or the system's, always holds them still.
    private func updateVisualizerMode() {
        let mode: VisualizerMode
        switch preferences.visualizer {
        case _ where preferences.motion.reduceMotion: mode = .still
        case "smooth": mode = .smooth
        case "ticked": mode = .ticked
        case "still": mode = .still
        case "live" where soundListener != nil: mode = power.isLowPowerMode ? .still : .live
        default: mode = power.isLowPowerMode ? .still : .ticked
        }
        if mode == .live, controller.state.soundListener == nil { controller.state.soundListener = soundListener }
        if controller.state.visualizerMode != mode { controller.state.visualizerMode = mode }
        if preferences.visualizer == "live", let visualizerApplied, visualizerApplied != "live" { soundListener?.ask() }
        visualizerApplied = preferences.visualizer
    }

    /// What `lilt doctor` prints.
    private var health: HealthReport {
        let screen = placement.flatMap { place in NSScreen.screens.first { DisplayFacts($0).id == place.screenID } }
        let targets = AgentHookTarget.allCases.map { ($0, AgentHookInstaller.status($0, cliPath: AgentHookInstaller.cliPath(bundle: Bundle.main.bundleURL))) }
        func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
        return HealthReport(version: AppVersion.display(short: info("CFBundleShortVersionString"), build: info("CFBundleVersion")), process: ProcessInfo.processInfo.processIdentifier, checks: [
            .island(on: screen?.localizedName, hasNotch: placement?.notch.hasNotch == true, hidden: Array(controller.model.suppressions)),
            .nowPlaying(isOn: preferences[.nowPlaying], nowPlaying.status.health),
            .accessibility(isWanted: wantsHUDReplacement, isGranted: hudReplacement.status != .needsAccessibility),
            .calendar(isOn: preferences[.calendar], isGranted: CalendarSource.access == .granted),
            .agents(isOn: preferences[.agents], isListening: agents.isListening, socket: AgentHookInstaller.socketPath(),
                    connected: targets.filter { $0.1 == .current }.map(\.0.title), outdated: targets.filter { $0.1 == .outdated }.map(\.0.title)),
        ])
    }

    /// Nobody can see the island. Hidden, it draws nothing, so its clocks and frames stop with it.
    private func rest() {
        controller.send(.suppress(.asleep, true))
        dragWatcher.stop()
        tray.hide()
        clipboard.setResting(true)
        memory.trim()
    }

    /// Everything that a sleep can have moved or broken, looked at once.
    private func recover() {
        placeIsland()
        window.show()
        fullscreen.lookAgain()
        hudReplacement.refresh()
        nowPlaying.refresh()
        clipboard.setResting(false)
        dragWatcher.start()
        controller.send(.suppress(.asleep, false))
    }

    @objc private func screensChanged() {
        placeIsland()
        sleep.screensChanged()
    }

    private func placeIsland() {
        brightness.displaysChanged()
        guard let placement = IslandPlacement.current() else {
            controller.send(.suppress(.noDisplay, true))
            return
        }
        controller.send(.suppress(.noDisplay, false))
        controller.updateNotch(placement.notch)
        window.place(placement, canvas: controller.canvasSize)
        self.placement = placement
        pieces.screensChanged()
    }

    // MARK: - Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarItem.icon()
        item.menu = MenuBarItem.menu(target: self)
        statusItem = item
    }

    @objc func openIsland() {
        controller.send(.command(.expand))
    }

    @objc func toggleHidden(_ sender: NSMenuItem) {
        controller.send(.suppress(.userHidden, !isHiddenByUser))
    }

    private var isHiddenByUser: Bool { controller.model.suppressions.contains(.userHidden) }

    /// Hide Island is in two menus, so its title follows the island each time one opens.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleHidden(_:)) { item.title = isHiddenByUser ? "Show Island" : "Hide Island" }
        if item.action == #selector(floatActivity(_:)) {
            let activity = controller.model.pullable(from: .inside).flatMap { controller.model.activities[$0] }
            item.isHidden = activity == nil
            item.title = activity.map { "Float \(PageLabel(page: .activity($0.id), activity: $0).title)" } ?? ""
            item.representedObject = activity?.id.rawValue
        }
        if item.action == #selector(dockPieces) { item.isHidden = pieces.pieces.isEmpty }
        if item.action == #selector(ignorePlayer(_:)) {
            item.isHidden = nowPlaying.player == nil
            item.title = nowPlaying.player.map { "Never Show \($0.name) Here" } ?? ""
            item.representedObject = nowPlaying.player?.bundleID
        }
        if item.action == #selector(hidePage(_:)) {
            let page = controller.model.isExpanded ? PageLabel.labels(for: controller.model).first { $0.page == controller.model.expansion.page }?.kind : nil
            item.isHidden = page == nil
            item.representedObject = page
        }
        return true
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }
}

/// Receives the output menu's choice; menu items need an Objective-C target.
private final class OutputMenuTarget: NSObject {
    let onChoose: (AudioObjectID) -> Void

    init(onChoose: @escaping (AudioObjectID) -> Void) {
        self.onChoose = onChoose
    }

    @objc func choose(_ sender: NSMenuItem) {
        onChoose(AudioObjectID(sender.tag))
    }
}
