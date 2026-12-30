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
    @Test func onlyAClickShortcutOrAccessibilityPressTakesFocus() {
        #expect(ExpansionOrigin.click.takesKeyboardFocus)
        #expect(ExpansionOrigin.shortcut.takesKeyboardFocus)
        #expect(ExpansionOrigin.accessibility.takesKeyboardFocus)
        #expect(!ExpansionOrigin.hover.takesKeyboardFocus)
        #expect(!ExpansionOrigin.swipe.takesKeyboardFocus)
        #expect(!ExpansionOrigin.command.takesKeyboardFocus)
        #expect(!ExpansionOrigin.drag.takesKeyboardFocus)
    }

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
