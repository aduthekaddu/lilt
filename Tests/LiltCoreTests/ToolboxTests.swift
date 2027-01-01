import Foundation
import Testing
@testable import LiltCore

/// The user's arrangement by itself: what is stored, the order of the pages, and the tools on Home.
@Suite("Toolbox")
struct ToolboxTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func activity(_ id: ActivityID, _ source: String, _ priority: ActivityPriority = .active, age: TimeInterval = 0) -> Activity {
        Activity(id: id, source: source, priority: priority, content: .generic(GenericContent(title: id.rawValue, symbol: "star")),
                 startedAt: start.addingTimeInterval(-age))
    }

    @Test func everyPartHasItsOwnNameKeyAndSources() {
        #expect(Set(LiltPart.allCases.map(\.key)).count == LiltPart.allCases.count)
        #expect(Set(LiltPart.allCases.map(\.title)).count == LiltPart.allCases.count)
        #expect(LiltPart(source: "timer") == .timers)
        #expect(LiltPart(source: "external:github") == .scripts)
        #expect(LiltPart(source: WelcomeStep.source) == nil)
    }

    /// What earlier versions stored is still read, under the names they used.
    @Test func theOlderSwitchesKeepTheirKeys() {
        let keys: [LiltPart: String] = [.agents: "agentHooksEnabled", .calendar: "upcomingEvents", .clipboard: "clipboardHistory", .battery: "batteryMoments",
                                        .drives: "drives", .audioOutput: "audioOutputChanges", .volume: "volumeHUD", .brightness: "brightnessHUD"]
        for (part, key) in keys { #expect(part.key == key) }
        // The timers themselves are saved under this one.
        #expect(LiltPart.timers.key != "timers")
    }

    @Test func untouchedPagesKeepTheOrderOfWhatHappensNow() {
        let ranked = [activity("a", "timer"), activity("b", "nowplaying"), activity("c", "clipboard")]
        #expect(Toolbox().pages(of: ranked) == [.activity("a"), .activity("b"), .activity("c"), .home])
        #expect(Toolbox().pages(of: []) == [.home])
    }

    @Test func movedPagesKeepTheirPlaceWhateverHappens() {
        var toolbox = Toolbox()
        toolbox.move(.home, to: 0)
        toolbox.move(.part(.clipboard), to: 1)
        let ranked = [activity("t2", "timer", .urgent), activity("music", "nowplaying"), activity("t1", "timer"), activity("clips", "clipboard", .background)]
        #expect(toolbox.pages(of: ranked) == [.home, .activity("clips"), .activity("music"), .activity("t2"), .activity("t1")])
        toolbox.forgetOrder()
        #expect(toolbox.pages(of: ranked).last == .home)
    }

    /// A drive that was just connected, and the welcome.
    @Test func whatOnlyPopsUpComesAfterTheUsersPages() {
        var toolbox = Toolbox()
        toolbox.move(.home, to: 0)
        let ranked = [activity("disk", "drives"), activity("welcome", "welcome"), activity("clips", "clipboard", .background)]
        #expect(toolbox.pages(of: ranked) == [.home, .activity("clips"), .activity("disk"), .activity("welcome")])
    }

    @Test func aHiddenPageHasNoPlaceButThereIsAlwaysOnePage() {
        var toolbox = Toolbox()
        toolbox.setHidden(.home, true)
        #expect(toolbox.pages(of: [activity("t", "timer")]) == [.activity("t")])
        #expect(toolbox.pages(of: []) == [.home])
        toolbox.setHidden(.part(.timers), true)
        #expect(toolbox.pages(of: [activity("t", "timer"), activity("m", "nowplaying")]) == [.activity("m")])
        #expect(toolbox.pages(of: [activity("t", "timer")]) == [.home])
    }

    /// An order stored by a version without some of the pages.
    @Test func aPageThatIsNewGoesBehindTheOneItFollows() {
        let toolbox = Toolbox(isOn: { _ in true }, order: ["home", "shelf", "nowPlaying"], hidden: [], tools: nil)
        #expect(toolbox.pageList == [.home, .part(.shelf), .part(.clipboard), .part(.mirror), .part(.vitals), .part(.nowPlaying), .part(.timers), .part(.agents), .part(.calendar), .part(.scripts), .part(.stayAwake)])
        #expect(Set(toolbox.pageList) == Set(PageKind.all))
    }

    @Test(arguments: 0..<40) func everyPageStaysInTheListOnceHoweverTheyAreMoved(seed: Int) {
        var random = SplitMix(seed: UInt64(seed))
        var toolbox = Toolbox()
        for _ in 0..<30 {
            let page = PageKind.all.randomElement(using: &random)!, place = Int.random(in: 0..<PageKind.all.count, using: &random)
            toolbox.move(page, to: place)
            #expect(toolbox.pageList.firstIndex(of: page) == place || toolbox.order.isEmpty)
            #expect(toolbox.pageList.count == PageKind.all.count && Set(toolbox.pageList) == Set(PageKind.all))
        }
        #expect(read(toolbox) == toolbox)
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func read(_ toolbox: Toolbox) -> Toolbox {
        let stored = toolbox.stored
        return Toolbox(isOn: { stored[$0.key] as? Bool ?? false }, order: stored[Toolbox.orderKey] as? [String] ?? [],
                       hidden: stored[Toolbox.hiddenKey] as? [String] ?? [], tools: stored[Toolbox.toolsKey] as? [String])
    }

    @Test func whatIsStoredIsReadBack() {
        var toolbox = Toolbox()
        toolbox.set(.shelf, on: false)
        toolbox.set(.volume, on: false)
        toolbox.move(.part(.shelf), to: 0)
        toolbox.setHidden(.part(.clipboard), true)
        toolbox.set(.notes, onHome: true)
        toolbox.move(.notes, to: 0)
        #expect(read(toolbox) == toolbox)
        // An empty row is a choice too, and not the row Lilt comes with.
        for tool in HomeTool.allCases { toolbox.set(tool, onHome: false) }
        #expect(read(toolbox).homeTools.isEmpty)
    }

    @Test func namesFromAnotherVersionAreLeftOut() {
        let toolbox = Toolbox(isOn: { _ in true }, order: ["teleprompter", "home", "home", "battery"], hidden: ["crystalBall", "shelf"], tools: ["dice", "notes", "notes", "focus"])
        #expect(toolbox.order == [.home])
        #expect(toolbox.hidden == [.part(.shelf)])
        #expect(toolbox.homeTools == [.notes, .focus])
    }

    @Test func aChangeStoresOnlyWhatChanged() {
        let old = Toolbox()
        var new = old
        #expect(new.keysChanged(from: old).isEmpty)
        new.set(.agents, on: false)
        #expect(new.keysChanged(from: old) == ["agentHooksEnabled"])
        new.move(.home, to: 0)
        new.set(.settings, onHome: true)
        new.setHidden(.part(.shelf), true)
        #expect(Set(new.keysChanged(from: old)) == ["agentHooksEnabled", Toolbox.orderKey, Toolbox.hiddenKey, Toolbox.toolsKey])
        for key in new.keysChanged(from: old) { #expect(new.stored[key] != nil) }
    }

    @Test func aToolLeavesHomeWithItsPartAndComesBackToItsPlace() {
        var toolbox = Toolbox()
        toolbox.set(.timers, on: false)
        #expect(toolbox.homeTools == [.stayAwake])
        toolbox.set(.timers, on: true)
        #expect(toolbox.homeTools == HomeTool.atFirst)
    }

    @Test func toolsGoToTheEndOfTheRowAndMoveInIt() {
        var toolbox = Toolbox()
        toolbox.set(.clipboard, onHome: true)
        #expect(toolbox.homeTools == [.focus, .stayAwake, .timers, .clipboard])
        toolbox.move(.clipboard, to: 1)
        toolbox.set(.focus, onHome: false)
        #expect(toolbox.homeTools == [.clipboard, .stayAwake, .timers])
        #expect(toolbox.toolList == [.clipboard, .stayAwake, .timers, .focus, .notes, .mirror, .settings])
        // A tool that is not on Home has no place there.
        toolbox.move(.focus, to: 0)
        #expect(toolbox.homeTools == [.clipboard, .stayAwake, .timers])
    }

    /// As in the open island's header, where only the pages of the moment stand.
    @Test func aPageMovedInTheHeaderGoesBehindItsNewNeighbour() {
        var toolbox = Toolbox()
        let shown: [PageKind] = [.part(.agents), .part(.timers), .home]
        toolbox.move(.home, behind: .part(.agents), shown: shown)
        #expect(toolbox.pageList.filter(shown.contains) == [.part(.agents), .home, .part(.timers)])
        #expect(Set(toolbox.pageList) == Set(PageKind.all))
        // First means first, also before a page that is not there now.
        toolbox.move(.part(.timers), behind: nil, shown: shown)
        #expect(toolbox.pageList.first == .part(.timers))
        let before = toolbox
        toolbox.move(.home, behind: .home, shown: shown)
        #expect(toolbox == before)
    }

    /// Two timers have two pages in the header and one place in the order.
    @Test func aMovePastSeveralTimersKeepsOnePlaceForAll() {
        var toolbox = Toolbox()
        toolbox.move(.home, behind: nil, shown: [.part(.timers), .part(.timers), .home])
        #expect(toolbox.pageList.count == PageKind.all.count)
        #expect(toolbox.pageList.first == .home)
        let timers = ["tea", "eggs"].map { Activity(id: ActivityID($0), source: "timer", priority: .active, content: .generic(GenericContent(title: $0, symbol: "timer")), startedAt: .now) }
        #expect(toolbox.pages(of: timers) == [.home, .activity("tea"), .activity("eggs")])
        // One timer past the other moves nothing, and does not end the automatic order.
        var untouched = Toolbox()
        untouched.move(.part(.timers), behind: .part(.nowPlaying), shown: [.part(.nowPlaying), .part(.timers), .part(.timers), .home])
        #expect(untouched == Toolbox())
        // With a page between them, the second one past that page brings the two together.
        var apart = Toolbox()
        apart.move(.part(.timers), behind: nil, shown: [.part(.timers), .part(.nowPlaying), .part(.timers), .home])
        #expect(apart.pageList.first == .part(.timers))
        #expect(!apart.order.isEmpty)
    }

    /// The last tools lose their words first, and the timers keep their buttons.
    @Test func aFullRowKeepsWhatItCan() {
        let widths: [HomeTool: Double] = [.focus: 70, .stayAwake: 105, .timers: 190, .clipboard: 95, .notes: 70, .settings: 85]
        func words(_ tools: [HomeTool], in room: Double = 406) -> Set<HomeTool> {
            HomeTool.withWords(tools, wide: { widths[$0]! }, narrow: 26, gap: 6, room: room)
        }
        #expect(words(HomeTool.atFirst) == Set(HomeTool.atFirst))
        #expect(words([.focus, .stayAwake, .timers, .clipboard], in: 420) == [.focus, .stayAwake, .timers])
        #expect(words([.focus, .stayAwake, .timers, .clipboard, .notes]) == [.focus, .timers])
        #expect(words([.timers, .focus], in: 150) == [.timers])
        #expect(words([], in: 0) == [])
    }
}

/// The arrangement on the island: what is off is not there, and the pages are where the user put them.
@Suite("Arranged island")
struct ArrangedIslandTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func island(_ toolbox: Toolbox = Toolbox(), _ activities: [Activity] = []) -> IslandModel {
        var model = IslandModel(behavior: IslandBehavior(toolbox: toolbox))
        for activity in activities { _ = model.reduce(.upsert(activity, alert: false), now: start) }
        return model
    }

    private func activity(_ id: ActivityID, _ source: String, _ priority: ActivityPriority = .active, age: TimeInterval = 0) -> Activity {
        Activity(id: id, source: source, priority: priority, content: .generic(GenericContent(title: id.rawValue, symbol: "star")),
                 startedAt: start.addingTimeInterval(-age))
    }

    private var three: [Activity] {
        [activity("music", "nowplaying"), activity("tea", "timer", age: 10), activity("files", "shelf", .background)]
    }

    @Test func turningAPartOffTakesItsActivitiesAndPages() {
        var model = island(Toolbox(), three)
        _ = model.reduce(.command(.expand), now: start)
        _ = model.reduce(.selectPage(.activity("tea")), now: start)
        var toolbox = Toolbox()
        toolbox.set(.timers, on: false)
        _ = model.reduce(.setBehavior(IslandBehavior(toolbox: toolbox)), now: start)
        #expect(model.activities["tea"] == nil)
        #expect(model.pages == [.activity("music"), .activity("files"), .home])
        #expect(model.expansion.page == .activity("music"))
    }

    /// What its source had under way when it was turned off arrives late.
    @Test func nothingOfAPartThatIsOffComesOntoTheIsland() {
        var toolbox = Toolbox()
        for part in LiltPart.allCases { toolbox.set(part, on: false) }
        var model = island(toolbox)
        for source in ["nowplaying", "timer", "agent", "calendar", "external:x", "question", "keepawake", "shelf", "transform", "clipboard", "battery", "drives", "audio"] {
            #expect(model.reduce(.upsert(activity("x", source, .urgent), alert: true), now: start).isEmpty, "\(source)")
            #expect(model.activities.isEmpty && model.presentation == .dormant, "\(source)")
        }
        _ = model.reduce(.upsert(activity("hello", WelcomeStep.source), alert: true), now: start)
        #expect(model.peek == "hello")
    }

    @Test func aPeekLeavesWithItsPart() {
        var model = island()
        _ = model.reduce(.upsert(activity("disk", "drives"), alert: true), now: start)
        #expect(model.peek == "disk")
        var toolbox = Toolbox()
        toolbox.set(.drives, on: false)
        let effects = model.reduce(.setBehavior(IslandBehavior(toolbox: toolbox)), now: start)
        #expect(model.presentation == .dormant)
        #expect(effects.contains(.cancel(.peek)))
    }

    @Test func withoutTheShelfADragOpensNothing() {
        var toolbox = Toolbox()
        toolbox.set(.shelf, on: false)
        var model = island(toolbox)
        #expect(!model.takesFiles)
        _ = model.reduce(.dragEntered, now: start)
        #expect(!model.isDragging && !model.isExpanded)
    }

    @Test func movedPagesTakeTheirPlaceInTheOpenIslandAtOnce() {
        var model = island(Toolbox(), three)
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.pages == [.activity("music"), .activity("tea"), .activity("files"), .home])
        let shown = model.expansion.page
        var toolbox = Toolbox()
        toolbox.move(.part(.shelf), to: 0)
        toolbox.move(.home, to: 1)
        _ = model.reduce(.setBehavior(IslandBehavior(toolbox: toolbox)), now: start)
        #expect(model.pages == [.activity("files"), .home, .activity("music"), .activity("tea")])
        #expect(PageLabel.labels(for: model).map(\.page) == model.pages)
        #expect(model.expansion.page == shown)
        // The keys and two fingers go the same way.
        _ = model.reduce(.selectPage(.home), now: start)
        _ = model.reduce(.stepPage(forward: true), now: start)
        #expect(model.expansion.page == .activity("music"))
        for touch: PageSwipe.Touch in [.began(drawn: 0, distance: 500, at: 0), .moved(x: 200, y: 0, at: 0.5), .lifted(at: 1)] { _ = model.reduce(.pageSwipe(touch), now: start) }
        #expect(model.expansion.page == .home)
    }

    /// Changing something else in Settings does not shuffle the page buttons of an open island.
    @Test func anotherSettingLeavesTheOpenPagesWhereTheyAre() {
        var model = island(Toolbox(), three)
        _ = model.reduce(.command(.expand), now: start)
        _ = model.reduce(.upsert(activity("late", "timer", .urgent), alert: false), now: start)
        let pages = model.pages
        _ = model.reduce(.setBehavior(IslandBehavior(hoverDelay: 0.7)), now: start)
        #expect(model.pages == pages)
    }

    @Test func theFirstPageOfTheUsersOrderIsTheOneTheIslandOpensOn() {
        var toolbox = Toolbox()
        toolbox.move(.home, to: 0)
        var model = island(toolbox)
        _ = model.reduce(.upsert(activity("files", "shelf", .background), alert: false), now: start)
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.expansion.page == .home)
        _ = model.reduce(.command(.collapse), now: start)
        // News still goes first.
        _ = model.reduce(.upsert(activity("tea", "timer"), alert: false), now: start)
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.expansion.page == .activity("tea"))
    }

    @Test func aHiddenPageOpensFromItsPopUpAndHasAButtonWhileItIsOpen() {
        var toolbox = Toolbox()
        toolbox.setHidden(.part(.nowPlaying), true)
        var model = island(toolbox, three)
        #expect(model.presentation.kind == .compact)
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.expansion.page == .activity("tea"))
        #expect(!model.pages.contains(.activity("music")))
        _ = model.reduce(.command(.collapse), now: start)

        _ = model.reduce(.upsert(activity("music", "nowplaying"), alert: true), now: start)
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.expansion.page == .activity("music"))
        #expect(model.pages == [.activity("tea"), .activity("files"), .home, .activity("music")])
        // It keeps its place while the user looks at another one, so no button moves under the pointer.
        _ = model.reduce(.stepPage(forward: false), now: start)
        #expect(model.expansion.page == .home)
        #expect(model.pages.last == .activity("music"))
        _ = model.reduce(.selectPage(.activity("music")), now: start)
        _ = model.reduce(.command(.collapse), now: start)
        // Nobody asked for it this time.
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.expansion.page != .activity("music"))
    }

    /// Also when the row is put in order again: for something new, or because the user moves a page.
    @Test func aHiddenPageThatWasOpenedKeepsItsPlaceInAnOrderedRow() {
        var toolbox = Toolbox()
        toolbox.keepOrder()
        toolbox.setHidden(.part(.nowPlaying), true)
        var model = island(toolbox, three)
        _ = model.reduce(.upsert(activity("music", "nowplaying"), alert: true), now: start)
        _ = model.reduce(.command(.expand), now: start)
        _ = model.reduce(.selectPage(.home), now: start)
        _ = model.reduce(.upsert(activity("eggs", "timer", age: -1), alert: false), now: start)
        #expect(Set(model.pages) == [.activity("tea"), .activity("eggs"), .activity("files"), .home, .activity("music")])
        #expect(model.pages.last == .activity("music"))
        toolbox.move(.home, to: 0)
        _ = model.reduce(.setBehavior(IslandBehavior(toolbox: toolbox)), now: start)
        #expect(model.pages.first == .home && model.pages.last == .activity("music"))
        // A page that is hidden only now goes at once.
        toolbox.setHidden(.part(.shelf), true)
        _ = model.reduce(.setBehavior(IslandBehavior(toolbox: toolbox)), now: start)
        #expect(!model.pages.contains(.activity("files")) && model.pages.last == .activity("music"))
    }

    @Test func aHiddenPageIsNotHalfOfAPair() {
        var toolbox = Toolbox()
        let two = [activity("music", "nowplaying"), activity("tea", "timer")]
        #expect(island(toolbox, two).canShowDuo)
        toolbox.setHidden(.part(.timers), true)
        #expect(!island(toolbox, two).canShowDuo)
    }

    @Test func hidingHomeWhileItIsOpenLeavesItOpen() {
        var model = island(Toolbox(), three)
        _ = model.reduce(.command(.expand), now: start)
        _ = model.reduce(.selectPage(.home), now: start)
        var toolbox = Toolbox()
        toolbox.setHidden(.home, true)
        _ = model.reduce(.setBehavior(IslandBehavior(toolbox: toolbox)), now: start)
        #expect(model.expansion.page == .home && model.pages.last == .home)
        _ = model.reduce(.command(.collapse), now: start)
        _ = model.reduce(.command(.expand), now: start)
        #expect(!model.pages.contains(.home))
    }
}
