import Foundation
import Testing
import LiltCore

@Suite("Welcome")
struct WelcomeTests {
    private static let keys = "⌃⌥L"

    /// The steps from the first one through `events`, nil standing for a welcome that is over.
    private func steps(_ events: [WelcomeStep.Event], shortcut: String? = keys) -> [WelcomeStep?] {
        var step: WelcomeStep? = .open
        return events.map { event in
            step = step?.next(after: event, shortcut: shortcut)
            return step
        }
    }

    @Test func everyStepIsDoneByDoingIt() {
        #expect(steps([.opened(.hover), .fileLanded, .shortcutPressed, .timeRanOut])
            == [.dropFile, .pressShortcut(Self.keys), .farewell, nil])
    }

    @Test func withoutAShortcutThereIsNoStepForIt() {
        #expect(steps([.opened(.hover), .fileLanded, .timeRanOut], shortcut: nil) == [.dropFile, .farewell, nil])
    }

    @Test(arguments: [ExpansionOrigin.hover, .click, .swipe, .accessibility])
    func openingTheIslandByPointingAtItIsTheFirstStep(origin: ExpansionOrigin) {
        #expect(steps([.opened(origin)]) == [.dropFile])
    }

    /// Nobody has learnt where to point from an island that a script, a key or a drag opened.
    @Test(arguments: [ExpansionOrigin.command, .shortcut, .drag])
    func openingItAnotherWayIsNot(origin: ExpansionOrigin) {
        #expect(steps([.opened(origin)]) == [.open])
    }

    @Test func aFileDroppedAheadOfItsStepIsNotAskedForAgain() {
        #expect(steps([.opened(.drag), .fileLanded]) == [.open, .pressShortcut(Self.keys)])
    }

    @Test func theShortcutStepFollowsTheShortcut() {
        let step = WelcomeStep.pressShortcut(Self.keys)
        #expect(step.next(after: .shortcutChanged, shortcut: "⌥Space") == .pressShortcut("⌥Space"))
        #expect(step.next(after: .shortcutChanged, shortcut: nil) == .farewell)
        for other in [WelcomeStep.open, .dropFile, .farewell] {
            #expect(other.next(after: .shortcutChanged, shortcut: "⌥Space") == other)
        }
    }

    @Test func whatBelongsToAnotherStepChangesNothing() {
        #expect(WelcomeStep.open.next(after: .shortcutPressed, shortcut: Self.keys) == .open)
        #expect(WelcomeStep.dropFile.next(after: .shortcutPressed, shortcut: Self.keys) == .dropFile)
        #expect(WelcomeStep.dropFile.next(after: .opened(.hover), shortcut: Self.keys) == .dropFile)
        #expect(WelcomeStep.pressShortcut(Self.keys).next(after: .fileLanded, shortcut: Self.keys) == .pressShortcut(Self.keys))
        for event in [WelcomeStep.Event.opened(.hover), .fileLanded, .shortcutPressed] {
            #expect(WelcomeStep.farewell.next(after: event, shortcut: Self.keys) == .farewell)
            #expect(WelcomeStep.moveToApplications.next(after: event, shortcut: Self.keys) == .moveToApplications)
        }
    }

    @Test(arguments: [WelcomeStep.open, .dropFile, .pressShortcut(keys), .farewell, .moveToApplications], [WelcomeStep.Event.skipped, .timeRanOut])
    func skippingAndWaitingTooLongEndItAtAnyStep(step: WelcomeStep, event: WelcomeStep.Event) {
        #expect(step.next(after: event, shortcut: Self.keys) == nil)
    }

    private func content(_ step: WelcomeStep, opensOnHover: Bool = true) throws -> GenericContent {
        guard case .generic(let content) = step.activity(opensOnHover: opensOnHover, now: Date()).content else {
            throw CancellationError()
        }
        return content
    }

    @Test func theFirstStepNamesTheWayThatOpensTheIsland() throws {
        #expect(try content(.open, opensOnHover: true).title.hasPrefix("Rest the pointer here"))
        #expect(try content(.open, opensOnHover: false).title.hasPrefix("Click here"))
    }

    @Test func theShortcutStepShowsItsKeys() throws {
        #expect(try content(.pressShortcut("⌥Space")).title == "Press ⌥Space")
    }

    @Test func everythingAskedForCanBeSkipped() throws {
        for step in [WelcomeStep.open, .dropFile, .pressShortcut(Self.keys)] {
            #expect(try content(step).actions.map(\.title) == ["Skip"])
        }
        #expect(try content(.moveToApplications).actions.map(\.title) == ["OK"])
        #expect(try content(.farewell).actions.isEmpty)
    }
}
