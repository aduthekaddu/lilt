import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// Drives a model and keeps the latest timer for each slot, the way the app's controller does.
private struct FocusHarness {
    var model = IslandModel()
    var pending: [TimerSlot: TimerToken] = [:]
    var effects: [IslandEffect] = []
    var now = t0

    mutating func send(_ event: IslandEvent) {
        let produced = model.reduce(event, now: now)
        effects += produced
        for effect in produced {
            switch effect {
            case .schedule(let scheduled, _): pending[scheduled.slot] = scheduled
            case .cancel(let slot): pending[slot] = nil
            default: break
            }
        }
    }

    mutating func fire(_ slot: TimerSlot) {
        guard let scheduled = pending.removeValue(forKey: slot) else {
            Issue.record("no pending timer for \(slot)")
            return
        }
        send(.timerFired(scheduled))
    }
}

@Suite("Keyboard focus")
struct KeyboardFocusTests {
    @Test func hoverOpenNeverAsksForFocus() {
        var h = FocusHarness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        #expect(h.model.expansion == .expanded(page: .home, origin: .hover))
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.send(.pointerExited)
        h.fire(.collapse)
        #expect(h.model.expansion == .collapsed)
        #expect(h.effects.contains(.releaseKeyboardFocus))
        #expect(h.effects.last == .watchOutsideClicks(false))
    }

    /// Pressed by an accessibility client on an island that opened without the keyboard.
    @Test func typingAsksForFocusAndClosingGivesItBack() {
        var h = FocusHarness()
        h.send(.command(.expand))
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.send(.editing(true))
        #expect(h.effects.last == .claimKeyboardFocus)
        h.send(.command(.collapse))
        #expect(h.effects.contains(.releaseKeyboardFocus))
    }

    @Test func clickOpenAsksForFocusAndClosingGivesItBack() {
        var h = FocusHarness()
        h.send(.clicked)
        #expect(h.model.expansion == .expanded(page: .home, origin: .click))
        #expect(h.effects.contains(.claimKeyboardFocus))
        let claim = h.effects.firstIndex(of: .claimKeyboardFocus)
        let watch = h.effects.firstIndex(of: .watchOutsideClicks(true))
        #expect(claim != nil && watch != nil && claim! < watch!)
        h.effects.removeAll()
        h.send(.escape)
        #expect(h.model.expansion == .collapsed)
        #expect(h.effects.contains(.releaseKeyboardFocus))
        #expect(h.effects.last == .watchOutsideClicks(false))
    }

    @Test func aClickThatConfirmsAHoverOpenAsksForFocusOnce() {
        var h = FocusHarness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.effects.removeAll()
        h.now += 0.2
        h.send(.clicked)
        #expect(h.effects == [.claimKeyboardFocus])
        h.send(.clicked)
        #expect(h.effects == [.claimKeyboardFocus])
        h.send(.escape)
        #expect(!h.model.isExpanded)
        #expect(h.effects.contains(.releaseKeyboardFocus))
    }

    @Test func scriptOpenAndToggleNeverAskForFocus() {
        var h = FocusHarness()
        h.send(.command(.expand))
        #expect(h.model.expansion == .expanded(page: .home, origin: .command))
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.send(.command(.toggle))
        #expect(h.model.expansion == .collapsed)
        h.effects.removeAll()
        h.send(.command(.toggle))
        #expect(h.model.isExpanded)
        #expect(!h.effects.contains(.claimKeyboardFocus))
    }

    @Test func shortcutOpensWithFocusAndClosesAgain() {
        var h = FocusHarness()
        h.send(.shortcut)
        #expect(h.model.expansion == .expanded(page: .home, origin: .shortcut))
        #expect(h.effects.contains(.claimKeyboardFocus))
        h.send(.shortcut)
        #expect(h.model.expansion == .collapsed)
        #expect(h.effects.contains(.releaseKeyboardFocus))
    }

    @Test func accessibilityPressOpensWithFocusAndDoesNotToggleClosed() {
        var h = FocusHarness()
        h.send(.accessibilityPress)
        #expect(h.model.expansion == .expanded(page: .home, origin: .accessibility))
        #expect(h.effects.contains(.claimKeyboardFocus))
        h.send(.accessibilityPress)
        #expect(h.model.isExpanded)
    }

    @Test func suppressedIslandDoesNotTakeFocus() {
        var h = FocusHarness()
        h.send(.suppress(.userHidden, true))
        h.send(.clicked)
        h.send(.shortcut)
        h.send(.accessibilityPress)
        #expect(!h.model.isExpanded)
        #expect(!h.effects.contains(.claimKeyboardFocus))
    }

    @Test func swipeAndDragDoNotAskForFocus() {
        var h = FocusHarness()
        h.send(.swipe(.down))
        #expect(h.model.expansion == .expanded(page: .home, origin: .swipe))
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.send(.escape)
        h.send(.dragEntered)
        h.send(.dropped)
        #expect(h.model.isExpanded)
        #expect(!h.effects.contains(.claimKeyboardFocus))
    }

    @Test func plainEscapeIsTheCloseEvent() {
        #expect(IslandKeyChord(code: IslandKeyChord.escapeCode).event == .escape)
        #expect(IslandKeyChord(code: IslandKeyChord.escapeCode, shift: true).event == nil)
        #expect(IslandKeyChord(code: IslandKeyChord.escapeCode, control: true).event == nil)
        #expect(IslandKeyChord(code: IslandKeyChord.escapeCode, option: true).event == nil)
        #expect(IslandKeyChord(code: IslandKeyChord.escapeCode, command: true).event == nil)
        #expect(IslandKeyChord(code: 36).event == nil)
        #expect(IslandKeyChord(code: 0).event == nil)
    }

    @Test func navigationKeysReachControlsAndOtherKeysDoNot() {
        #expect(IslandKeyChord(code: 48).forwardsToControls)
        #expect(IslandKeyChord(code: 48, shift: true).forwardsToControls)
        #expect(!IslandKeyChord(code: 48, command: true).forwardsToControls)
        #expect(!IslandKeyChord(code: 48, option: true).forwardsToControls)
        #expect(!IslandKeyChord(code: 48, control: true).forwardsToControls)
        #expect(IslandKeyChord(code: 36).forwardsToControls)
        #expect(IslandKeyChord(code: 49).forwardsToControls)
        for code: UInt16 in [123, 124, 125, 126] {
            #expect(IslandKeyChord(code: code).forwardsToControls)
        }
        #expect(!IslandKeyChord(code: IslandKeyChord.escapeCode).forwardsToControls)
        #expect(!IslandKeyChord(code: 0).forwardsToControls)
        #expect(!IslandKeyChord(code: 0, command: true).forwardsToControls)
    }

    @Test func quickActionNumberKeysAndPageStepBracketsWork() {
        #expect(IslandKeyChord(code: 18).actionEvent == .pressAction(index: 0))
        #expect(IslandKeyChord(code: 19).actionEvent == .pressAction(index: 1))
        #expect(IslandKeyChord(code: 20).actionEvent == .pressAction(index: 2))
        #expect(IslandKeyChord(code: 18, command: true).actionEvent == nil)
        #expect(IslandKeyChord(code: 33).pageStepEvent == .stepPage(forward: false))
        #expect(IslandKeyChord(code: 30).pageStepEvent == .stepPage(forward: true))
        #expect(IslandKeyChord(code: 30, shift: true).pageStepEvent == nil)
        #expect(IslandKeyChord(code: 9, command: true).isPaste)
        #expect(!IslandKeyChord(code: 9).isPaste)

        var h = FocusHarness()
        let act = Activity(id: "a", source: "test", priority: .active,
                           content: .generic(GenericContent(title: "Ask", symbol: "star",
                                                            actions: [ActivityAction(id: "allow", title: "Allow", symbol: nil),
                                                                      ActivityAction(id: "deny", title: "Deny", symbol: nil)])),
                           startedAt: t0)
        h.send(.upsert(act, alert: false))
        h.send(.clicked)
        #expect(h.model.expansion.page == .activity("a"))
        h.effects.removeAll()
        h.send(.pressAction(index: 1))
        #expect(h.effects == [.performAction("a", "deny")])
        h.effects.removeAll()
        h.send(.stepPage(forward: true))
        #expect(h.model.expansion.page == .home)
        #expect(h.effects.contains(.feedback(.pageTurn)))
        h.send(.stepPage(forward: false))
        #expect(h.model.expansion.page == .activity("a"))
    }
}

@Suite("Keyboard focus with VoiceOver on")
struct VoiceOverFocusTests {
    private static let on = IslandBehavior(voiceOver: true)
    private static let off = IslandBehavior(voiceOver: false)

    private func harness() -> FocusHarness { FocusHarness(model: IslandModel(behavior: Self.on)) }

    /// How each way of opening arrives, and what then closes it.
    @Test(arguments: [
        ([.pointerEntered, .pointerRested], .escape),
        ([.swipe(.down)], .swipe(.up)),
        ([.command(.expand)], .command(.collapse)),
        ([.command(.toggle)], .clickedOutside),
        ([.clicked], .escape),
        ([.shortcut], .shortcut),
        ([.accessibilityPress], .suppress(.fullscreen, true)),
    ] as [([IslandEvent], IslandEvent)])
    func everyWayOfOpeningTakesTheKeyboardAndClosingGivesItBack(opening: [IslandEvent], closing: IslandEvent) {
        var h = harness()
        for event in opening { h.send(event) }
        #expect(h.model.isExpanded)
        #expect(h.effects.filter { $0 == .claimKeyboardFocus }.count == 1)
        #expect(!h.effects.contains(.releaseKeyboardFocus))
        h.effects.removeAll()
        h.send(closing)
        #expect(!h.model.isExpanded)
        #expect(h.effects.filter { $0 == .releaseKeyboardFocus }.count == 1)
        #expect(!h.effects.contains(.claimKeyboardFocus))
    }

    @Test func whatComesByItselfLeavesTheKeyboardAlone() {
        var h = harness()
        h.send(.hud(HUDState(kind: .volume, level: 0.5)))
        h.send(.upsert(activity("track", holdsPeek: false), alert: true))
        #expect(h.model.peek == "track")
        h.send(.upsert(activity("question", holdsPeek: true), alert: true))
        h.fire(.hud)
        #expect(h.model.peek == "question")
        #expect(!h.effects.contains(.claimKeyboardFocus))
        // Opening the island is what brings VoiceOver to the question.
        h.send(.command(.expand))
        #expect(h.model.expansion.page == .activity("question"))
        #expect(h.effects.contains(.claimKeyboardFocus))
    }

    /// The keyboard came with the pointer or a script, so the next keys can be meant for the app in front.
    @Test(arguments: [
        ([.pointerEntered, .pointerRested], false),
        ([.swipe(.down)], false),
        ([.command(.expand)], false),
        ([.clicked], true),
        ([.shortcut], true),
        ([.accessibilityPress], true),
        ([.pointerEntered, .pointerRested, .clicked], true),
    ] as [([IslandEvent], Bool)])
    func keysPressButtonsOnlyOnAnIslandOpenedOnPurpose(opening: [IslandEvent], presses: Bool) {
        var h = harness()
        h.send(.upsert(activity("question", holdsPeek: true, actions: [ActivityAction(id: "allow", title: "Allow", symbol: nil)]), alert: true))
        for event in opening { h.send(event) }
        #expect(h.model.expansion.page == .activity("question"))
        for keys in [[IslandEvent.pressAction(index: 0)], [.selectAction(forward: true), .pressSelectedAction]] {
            h.effects.removeAll()
            for key in keys { h.send(key) }
            #expect(h.effects.contains(.performAction("question", "allow")) == presses)
        }
    }

    @Test func aDragTakesTheKeyboardOnlyOnceItsFilesLand() {
        var h = harness()
        h.send(.dragEntered)
        #expect(h.model.expansion.page == .dropZone)
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.send(.dropped)
        #expect(h.effects.contains(.claimKeyboardFocus))
        h.send(.dragEnded)
        h.fire(.collapse)
        #expect(h.effects.contains(.releaseKeyboardFocus))
    }

    @Test func aDragThatOnlyPassesNeverTakesTheKeyboard() {
        var h = harness()
        h.send(.dragEntered)
        h.send(.dragExited)
        h.fire(.collapse)
        #expect(!h.model.isExpanded)
        #expect(!h.effects.contains(.claimKeyboardFocus))
    }

    @Test func aDragOverAnOpenIslandLeavesItTheKeyboard() {
        var h = harness()
        h.send(.command(.expand))
        h.effects.removeAll()
        h.send(.dragEntered)
        h.send(.dropped)
        h.send(.dragEnded)
        #expect(!h.effects.contains(.releaseKeyboardFocus))
    }

    @Test func turnedOnWhileTheIslandIsOpenTakesTheKeyboard() {
        var h = FocusHarness()
        h.send(.command(.expand))
        #expect(!h.effects.contains(.claimKeyboardFocus))
        h.send(.setBehavior(Self.on))
        #expect(h.effects.last == .claimKeyboardFocus)
        h.effects.removeAll()
        // Any other setting changed later says the same again.
        h.send(.setBehavior(Self.on))
        #expect(h.effects.isEmpty)
    }

    @Test func turnedOnWhileTheIslandIsClosedLeavesTheKeyboardAlone() {
        var h = FocusHarness()
        h.send(.setBehavior(Self.on))
        #expect(h.effects.isEmpty)
    }

    @Test func turnedOffWhileTheIslandIsOpenGivesTheKeyboardBack() {
        var h = harness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        h.effects.removeAll()
        h.send(.setBehavior(Self.off))
        #expect(h.model.isExpanded)
        #expect(h.effects == [.releaseKeyboardFocus])
    }

    @Test func turnedOffLeavesTheKeyboardWhereAClickOrTypingTookIt() {
        var clicked = harness()
        clicked.send(.clicked)
        var typing = harness()
        typing.send(.command(.expand))
        typing.send(.editing(true))
        for var h in [clicked, typing] {
            h.effects.removeAll()
            h.send(.setBehavior(Self.off))
            #expect(h.effects.isEmpty)
            h.send(.command(.collapse))
            #expect(h.effects.contains(.releaseKeyboardFocus))
        }
    }

    private func activity(_ id: ActivityID, holdsPeek: Bool, actions: [ActivityAction] = []) -> Activity {
        Activity(id: id, source: "test", priority: .active,
                 content: .generic(GenericContent(title: "Title", symbol: "bolt", actions: actions)), startedAt: t0, holdsPeek: holdsPeek)
    }
}
