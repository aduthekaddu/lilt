import Foundation
import Testing
@testable import LiltCore

@Suite("Activity actions")
struct ActivityActionTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let eject = ActivityAction(id: "eject", title: "Eject", symbol: "eject.fill")
    private let erase = ActivityAction(id: "erase", title: "Erase", symbol: "trash", role: .destructive)

    private func generic(_ id: ActivityID, source: String = "drives", actions: [ActivityAction]) -> Activity {
        Activity(id: id, source: source, priority: .active,
                 content: .generic(GenericContent(title: "Drive", symbol: "externaldrive.fill", actions: actions)), startedAt: now)
    }

    @Test func thePeekShowsTheFirstActionAndTheOpenIslandUpToThree() {
        let more = (1...4).map { ActivityAction(id: "a\($0)", title: "A\($0)", symbol: "circle") }
        let activity = generic("drive:/Volumes/USB", actions: [eject] + more)
        #expect(activity.peekAction == eject)
        #expect(activity.actions.map(\.id) == ["eject", "a1", "a2"])
        #expect(activity.actions.count == GenericContent.maximumShownActions)
    }

    @Test func rolesAreKept() {
        let activity = generic("drive:/Volumes/USB", actions: [eject, erase])
        #expect(activity.actions.map(\.role) == [.normal, .destructive])
        #expect(ActivityAction(id: "x", title: "X", symbol: "x").role == .normal)
    }

    @Test func otherTemplatesAndEmptyListsOfferNothing() {
        let timer = Activity(id: "timer.1", source: "timer", priority: .active,
                             content: .timer(TimerContent(label: "Tea", duration: 60, endsAt: now)), startedAt: now)
        #expect(timer.actions.isEmpty)
        #expect(timer.peekAction == nil)
        #expect(generic("drive:/Volumes/USB", actions: []).peekAction == nil)
    }

    @Test func externalActivitiesNeverOfferActions() throws {
        let request = ExternalActivityRequest(action: .upsert, id: "build", title: "Building")
        let external = try request.activity(now: now)
        guard case .generic(let content) = external.content else { Issue.record("not generic"); return }
        #expect(content.actions.isEmpty)
        // Even an activity forged to look external with actions offers none.
        let forged = generic("ext:cli/build", source: "external:cli", actions: [eject])
        #expect(forged.actions.isEmpty)
        #expect(forged.peekAction == nil)
    }

    @Test func aPressRoutesToTheOwningSource() {
        let store = ActivityStore([generic("drive:/Volumes/USB", actions: [eject]),
                                   generic("event:abc@1", source: "calendar", actions: [UpcomingEvents.joinAction])])
        let drive = ActivityActionRouting.resolve(activity: "drive:/Volumes/USB", action: "eject", in: store)
        #expect(drive == ActionTarget(source: "drives", activity: "drive:/Volumes/USB", action: eject))
        let event = ActivityActionRouting.resolve(activity: "event:abc@1", action: "join", in: store)
        #expect(event?.source == "calendar")
        #expect(event?.action == UpcomingEvents.joinAction)
    }

    @Test func pressesThatNoLongerApplyGoNowhere() {
        let store = ActivityStore([generic("drive:/Volumes/USB", actions: [eject]),
                                   generic("ext:cli/build", source: "external:cli", actions: [eject])])
        // The action is not offered, the activity is gone, or it is external.
        #expect(ActivityActionRouting.resolve(activity: "drive:/Volumes/USB", action: "join", in: store) == nil)
        #expect(ActivityActionRouting.resolve(activity: "drive:/Volumes/Gone", action: "eject", in: store) == nil)
        #expect(ActivityActionRouting.resolve(activity: "ext:cli/build", action: "eject", in: store) == nil)
    }

    @Test func theOpenIslandGrowsForTheActionRow() {
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        let plain = generic("a", actions: [])
        let withActions = generic("b", actions: [eject])
        let base = IslandLayout.expandedSize(for: .activity("a"), activity: plain, notch: notch)
        let grown = IslandLayout.expandedSize(for: .activity("b"), activity: withActions, notch: notch)
        #expect(grown.height == base.height + IslandLayout.actionRowHeight)
        #expect(grown.width == base.width)
        // The panel still fits the tallest page.
        #expect(grown.height * 1.1 + 56 <= IslandLayout(notch: notch).canvasSize.height)
    }

    @Test(arguments: OpenSize.allCases)
    func aPageWithActionsIsTallerAndFitsTheCanvasAtEveryOpenSize(size: OpenSize) {
        let overshoot = 1 + MotionSystem(preset: .lively).spring(.open).overshoot
        let notches = [NotchMetrics(width: 179, height: 32, hasNotch: true), NotchMetrics(width: 185, height: 38, hasNotch: true),
                       NotchMetrics(width: 330, height: 32, hasNotch: true), .simulated(menuBarHeight: 24)]
        for notch in notches {
            let plain = generic("a", actions: [])
            let withActions = generic("b", actions: [eject])
            let base = IslandLayout.expandedSize(for: .activity("a"), activity: plain, notch: notch, openSize: size)
            let grown = IslandLayout.expandedSize(for: .activity("b"), activity: withActions, notch: notch, openSize: size)
            #expect(grown.width == base.width)
            // The row scales with the page: whole points, and its standard height times the factor.
            #expect(grown.height == grown.height.rounded())
            #expect(abs(grown.height - base.height - size.scale(IslandLayout.actionRowHeight)) <= 1)
            // The layout opens at that size, and the panel (measured at Large) holds it with overshoot.
            let layout = IslandLayout(notch: notch, openSize: size)
            let open = layout.geometry(for: .expanded(page: .activity("b"), activity: withActions))
            #expect(open.width == grown.width && open.height == grown.height)
            let canvas = layout.canvasSize
            #expect(grown.width * overshoot + 40 <= canvas.width, "\(size)")
            #expect(grown.height * overshoot + 30 <= canvas.height, "\(size)")
        }
        // The drop zone never grows, whatever the shelf holds.
        let notch = NotchMetrics(width: 179, height: 32, hasNotch: true)
        #expect(IslandLayout.expandedSize(for: .dropZone, activity: nil, notch: notch, openSize: size).height
            == IslandLayout.expandedSize(for: .shelf, notch: notch, openSize: size).height)
    }

    @Test func thePeekButtonSitsInsideThePeekBelowTheWings() {
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        let layout = IslandLayout(notch: notch)
        let frame = layout.peekActionFrame()
        let peek = layout.geometry(for: .peek(generic("a", actions: [eject])))
        #expect(frame.x + frame.width <= peek.width / 2 - IslandLayout.peekInset + 1e-9)
        #expect(frame.x > 0)
        #expect(frame.y >= notch.height)
        #expect(frame.y + frame.height <= peek.height)
        #expect(frame.width == IslandLayout.peekActionSize.width)
    }

    /// It covers no words and leaves the action button alone.
    @Test func thePeeksCloseButtonFitsLeftOfTheText() {
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        let layout = IslandLayout(notch: notch)
        let frame = layout.peekDismissFrame(for: generic("a", actions: [eject]))
        let peek = layout.geometry(for: .peek(generic("a", actions: [eject])))
        #expect(frame.x > -peek.width / 2)
        #expect(frame.x + frame.width <= -peek.width / 2 + IslandLayout.peekInset)
        // Above the rounded bottom corner.
        #expect(frame.y >= notch.height && frame.y + frame.height / 2 <= peek.height - peek.bottomRadius)
        #expect(frame.x + frame.width < layout.peekActionFrame().x)
    }
}
