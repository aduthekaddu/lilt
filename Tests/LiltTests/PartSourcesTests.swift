import Foundation
import LiltCore
import Testing
@testable import Lilt

/// Off means off: what a part runs stops, what it shows leaves, and both stay away after a relaunch.
@MainActor
@Suite("Parts that are off")
struct PartSourcesTests {
    private final class CountedSource: ActivitySource {
        private(set) var starts = 0, stops = 0
        func start(_ host: ActivityHost) { starts += 1 }
        func stop() { stops += 1 }
    }

    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let host: ActivityHost

    init() { host = ActivityHost(controller: controller) }

    @Test(arguments: LiltPart.allCases)
    func aPartRunsOnlyWhileItIsOn(_ part: LiltPart) {
        let sources = Dictionary(uniqueKeysWithValues: LiltPart.allCases.map { ($0, CountedSource()) })
        let parts = PartSources { [sources[$0]!] }
        var toolbox = Toolbox()
        toolbox.set(part, on: false)
        parts.follow(toolbox, host: host)
        #expect(sources[part]!.starts == 0, "It ran although it was off from the start.")
        #expect(sources.filter { $0.key != part }.allSatisfy { $0.value.starts == 1 })
        toolbox.set(part, on: true)
        parts.follow(toolbox, host: host)
        // Any other setting applies them all again.
        parts.follow(toolbox, host: host)
        #expect(sources[part]!.starts == 1 && sources[part]!.stops == 0)
        toolbox.set(part, on: false)
        parts.follow(toolbox, host: host)
        parts.follow(toolbox, host: host)
        #expect(sources[part]!.stops == 1)
        #expect(sources.filter { $0.key != part }.allSatisfy { $0.value.starts == 1 && $0.value.stops == 0 })
    }

    @Test func theShelfLeavesWithItsFilesAndComesBackWithThem() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-part-\(UUID().uuidString).txt")
        try Data("a".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let shelf = ShelfSource(defaults: MemoryDefaults())
        defer { shelf.stop() }
        shelf.start(host)
        #expect(shelf.add([file]).count == 1)
        #expect(controller.model.activities[IslandModel.shelfID] != nil)
        shelf.stop()
        #expect(controller.model.activities[IslandModel.shelfID] == nil)
        #expect(shelf.add([file]).isEmpty)
        // A button of the page that is fading out.
        shelf.clear()
        #expect(controller.model.activities[IslandModel.shelfID] == nil)
        shelf.start(host)
        #expect(await until { shelf.shelf.items.count == 1 && controller.model.activities[IslandModel.shelfID] != nil })
    }

    @Test func noTimerStartsWhileTheyAreOff() {
        let timers = TimerSource(defaults: MemoryDefaults())
        timers.playsSound = false
        timers.start(host)
        #expect(timers.startTimer(duration: 300, label: "Tea") != nil)
        timers.stop()
        #expect(controller.model.activities.isEmpty)
        #expect(timers.startTimer(duration: 300, label: "Eggs") == nil)
        #expect(timers.startFocus() == nil)
        #expect(controller.model.activities.isEmpty)
        timers.start(host)
        defer { timers.stop() }
        #expect(controller.model.activities.count == 1, "The timer that was running did not come back.")
    }

    @Test func activitiesOfScriptsLeaveWithThem() throws {
        let external = ExternalActivityReceiver()
        external.start(host)
        let parsed = try CommandLineOptions.parse(["start", "build", "--title", "Building"])
        var payload = ""
        try ActivityCommand.run(action: "start", id: "build", options: parsed.options, now: Date()) { payload = $0 }
        _ = external.handle(payload)
        #expect(controller.model.activities["ext:cli/build"] != nil)
        external.stop()
        #expect(controller.model.activities.isEmpty)
    }

    /// The first Undo's time runs out while a second one is offered, after Timers was off and on again.
    @Test func anUndoFromBeforeTheSwitchEndsNoLaterOne() throws {
        let timers = TimerSource(defaults: MemoryDefaults())
        var deadlines: [@MainActor () -> Void] = []
        timers.after = { deadlines.append($1) }
        timers.start(host)
        defer { timers.stop() }
        #expect(timers.cancel(try #require(timers.startTimer(duration: 300, label: "Tea"))))
        timers.stop()
        timers.start(host)
        let eggs = try #require(timers.startTimer(duration: 300, label: "Eggs"))
        #expect(timers.cancel(eggs))
        #expect(deadlines.count == 2)
        deadlines[0]()
        timers.undo()
        #expect(controller.model.activities[eggs] != nil, "The earlier deadline took the Undo away.")
    }

    @Test func aCommandForAPartThatIsOffIsRefused() {
        let timers = TimerSource(defaults: MemoryDefaults())
        timers.start(host)
        defer { timers.stop() }
        let commands = CommandReceiver(controller: controller, timers: timers)
        commands.isOn = { $0 != .timers && $0 != .clipboard && $0 != .stayAwake }
        for command in ["timer:300:Tea", "timers", "cancel-timer:timer", "clipboard", "awake"] {
            guard case .refused(let reason) = commands.handle(command) else {
                Issue.record("\(command) was accepted")
                continue
            }
            #expect(reason.contains("Settings > Toolbox"))
        }
        #expect(controller.model.activities.isEmpty)
        #expect(commands.handle("expand") == .accepted())
    }

    /// The battery is read when a watch begins, not reported: nobody saw it change.
    @Test func theBatteryIsWatchedOnlyForItsPart() {
        var level = 0.8
        let power = PowerMonitor(battery: { PowerSnapshot(level: level, isCharging: false, isPluggedIn: false) }, lowPowerMode: { false })
        power.start()
        defer { power.stop() }
        var changes: [Double] = []
        power.onChange = { changes.append($1.level) }
        level = 0.1
        power.watchesBattery = true
        #expect(changes.isEmpty)
        level = 0.09
        power.refresh()
        #expect(changes == [0.09])
    }
}

@MainActor
@Suite("Stored toolbox")
struct StoredToolboxTests {
    private let defaults = MemoryDefaults()

    private var stored: [String: Any] { defaults.persistentDomain(forName: "") ?? [:] }

    /// The switches of earlier versions still count, and the pages stand as they did.
    @Test func anUpdateKeepsWhatTheUserHad() {
        defaults.set(false, forKey: "batteryMoments")
        defaults.set(false, forKey: "clipboardHistory")
        defaults.set(true, forKey: "upcomingEvents")
        let toolbox = Preferences(defaults: defaults).toolbox
        // What came with this version and asks for a permission is off until the user wants it.
        #expect(toolbox.off == [.battery, .clipboard, .mirror])
        #expect(toolbox.order.isEmpty && toolbox.hidden.isEmpty)
        #expect(toolbox.homeTools == HomeTool.atFirst)
        #expect(stored.count == 3, "Reading the settings stored some.")
    }

    @Test func aNewLiltHasEverythingButWhatAsksForAPermission() {
        #expect(Preferences(defaults: defaults).toolbox == Toolbox(off: [.calendar, .mirror]))
    }

    @Test func theArrangementIsThereAfterARelaunch() {
        let preferences = Preferences(defaults: defaults)
        preferences[.shelf] = false
        preferences.toolbox.move(.home, to: 0)
        preferences.toolbox.setHidden(.part(.scripts), true)
        preferences.toolbox.set(.notes, onHome: true)
        preferences.toolbox.move(.notes, to: 0)
        let next = Preferences(defaults: defaults)
        #expect(next.toolbox == preferences.toolbox)
        #expect(!next[.shelf] && next.toolbox.pageList.first == .home)
        #expect(Set(stored.keys) == [LiltPart.shelf.key, Toolbox.orderKey, Toolbox.hiddenKey, Toolbox.toolsKey])
    }

    @Test func everyChangeIsAppliedOnceAndNoChangeIsNot() {
        let preferences = Preferences(defaults: defaults)
        var changes = 0
        preferences.onChange = { changes += 1 }
        preferences[.shelf] = false
        #expect(changes == 1)
        preferences[.shelf] = false
        preferences.toolbox.move(.home, to: preferences.toolbox.pageList.firstIndex(of: .home)!)
        #expect(changes == 1)
    }

    /// Lilt then watches no drag anywhere on the Mac.
    @Test func withoutTheShelfNoDragIsFollowed() {
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.dragOptions.shake)
        #expect(preferences.dragOptions.trayKey == TrayKey.none)
        preferences.trayKey = TrayKey.shift.rawValue
        #expect(preferences.dragOptions.trayKey == TrayKey.shift)
        preferences[.shelf] = false
        #expect(!preferences.dragOptions.shake && !preferences.dragOptions.approach && preferences.dragOptions.trayKey == TrayKey.none)
        #expect(!preferences.dragOptions.isEnabled)
    }
}
