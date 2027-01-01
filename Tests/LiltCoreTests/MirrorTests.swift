import Foundation
import Testing
@testable import LiltCore

@Suite("When the mirror's camera is on")
struct MirrorLensTests {
    private let desk = MirrorCamera(id: "desk", name: "Desk Camera", kind: .external)
    private let lid = MirrorCamera(id: "lid", name: "FaceTime HD Camera", kind: .builtIn)

    /// A lens whose camera is on and shows a picture.
    private func open() -> MirrorLens {
        var lens = MirrorLens()
        #expect(lens.handle(.pageIsThere(press: 1)) == [.start(look: 1, camera: nil)])
        #expect(lens.handle(.camera(look: 1, .starts(lid, among: [lid, desk]))) == [])
        #expect(lens.handle(.camera(look: 1, .shows)) == [])
        #expect(lens.content.sight == .open(lid))
        return lens
    }

    @Test func aPressOpensItAndLeavingThePageTurnsItOff() {
        var lens = open()
        #expect(lens.handle(.pageWent) == [.stop(look: 1)])
        #expect(lens.content == MirrorContent() && lens.look == nil)
        // Said again, it does nothing.
        #expect(lens.handle(.pageWent) == [])
    }

    @Test func slidingToThePageTurnsNothingOn() {
        var lens = MirrorLens()
        #expect(lens.handle(.pageIsThere(press: nil)) == [])
        #expect(lens.content.sight == .shut && lens.look == nil)
        #expect(lens.content.actions == [MirrorContent.look])
        #expect(lens.handle(.pressed) == [.start(look: 1, camera: nil)])
        // The island goes on saying how the page was reached.
        #expect(lens.handle(.pageIsThere(press: nil)) == [])
        #expect(lens.look == 1)
    }

    @Test func aPressWithoutThePageDoesNothing() {
        var lens = MirrorLens()
        #expect(lens.handle(.pressed) == [])
        #expect(lens.look == nil)
    }

    /// The user closes the page while macOS still asks, or while the camera starts.
    @Test(arguments: [MirrorLens.Report.asking, .shows, .shared(true), .failed(.refused), .lapsed])
    func whatComesLateBelongsToALookThatIsOver(_ report: MirrorLens.Report) {
        var lens = MirrorLens()
        _ = lens.handle(.pageIsThere(press: 1))
        #expect(lens.handle(.pageWent) == [.stop(look: 1)])
        #expect(lens.handle(.camera(look: 1, report)) == [])
        #expect(lens.content == MirrorContent() && lens.look == nil)
        // Nor does it reach the next one.
        #expect(lens.handle(.pageIsThere(press: 2)) == [.start(look: 2, camera: nil)])
        #expect(lens.handle(.camera(look: 1, report)) == [])
        #expect(lens.content.sight == .opening && lens.look == 2)
    }

    /// The Mac slept or was locked on the open page. Nobody pressed anything since.
    @Test func comingBackToThePageTakesAnotherPress() {
        var lens = open()
        _ = lens.handle(.pageWent)
        #expect(lens.handle(.pageIsThere(press: 1)) == [])
        #expect(lens.content.sight == .shut)
        #expect(lens.handle(.pageIsThere(press: 2)) == [.start(look: 2, camera: nil)])
    }

    @Test func pressingThePageButtonAgainChangesNothingWhileItIsOn() {
        var lens = open()
        #expect(lens.handle(.pageIsThere(press: 2)) == [])
        _ = lens.handle(.camera(look: 1, .failed(.silent)))
        #expect(lens.handle(.pageIsThere(press: 2)) == [])
        #expect(lens.handle(.pageIsThere(press: 3)) == [.start(look: 2, camera: nil)])
    }

    @Test func aFaultLetsGoOfTheCameraAndSaysWhatToDo() {
        for (fault, actions) in [(MirrorFault.refused, [MirrorContent.allow, MirrorContent.lookAgain]), (.silent, [MirrorContent.lookAgain]), (.noCamera, []), (.restricted, []), (.unavailable, [])] {
            var lens = MirrorLens()
            _ = lens.handle(.pageIsThere(press: 1))
            #expect(lens.handle(.camera(look: 1, .failed(fault))) == [.stop(look: 1)])
            #expect(lens.content.sight == .fault(fault) && lens.look == nil)
            #expect(lens.content.actions == actions && lens.content.words != nil)
        }
    }

    @Test func aCameraThatComesShowsByItselfWhereOneWasMissing() {
        var lens = MirrorLens()
        _ = lens.handle(.pageIsThere(press: 1))
        _ = lens.handle(.camera(look: 1, .failed(.noCamera)))
        #expect(lens.handle(.camerasChanged) == [.start(look: 2, camera: nil)])
        // While one is on, the other only comes to the menu.
        _ = lens.handle(.camera(look: 2, .starts(lid, among: [lid])))
        #expect(lens.handle(.camerasChanged) == [.list(look: 2)])
        _ = lens.handle(.camera(look: 2, .cameras([lid, desk])))
        #expect(lens.content.cameras == [lid, desk] && lens.look == 2)
        _ = lens.handle(.camera(look: 2, .cameras([lid])))
        #expect(lens.handle(.chose("desk")) == [], "It left, and is not in the menu any more.")
        // Nor does one turn on for a page that is gone.
        _ = lens.handle(.camera(look: 2, .failed(.noCamera)))
        _ = lens.handle(.pageWent)
        #expect(lens.handle(.camerasChanged) == [])
    }

    @Test func anotherCameraTakesThePlaceOfTheFirst() {
        var lens = open()
        #expect(lens.handle(.chose("desk")) == [.stop(look: 1), .start(look: 2, camera: "desk")])
        #expect(lens.content.sight == .opening && lens.content.cameras == [lid, desk])
        _ = lens.handle(.camera(look: 2, .starts(desk, among: [lid, desk])))
        #expect(lens.handle(.chose("desk")) == [])
        #expect(lens.handle(.chose("gone")) == [])
    }

    @Test func aCameraThatWentOffByItselfCanBeTurnedOnAgain() {
        var lens = open()
        #expect(lens.handle(.camera(look: 1, .lapsed)) == [.stop(look: 1)])
        #expect(lens.content.sight == .shut)
        #expect(lens.handle(.pressed) == [.start(look: 2, camera: nil)])
    }

    @Test func itSaysWhenTheLightIsNotOnlyForTheMirror() {
        var lens = open()
        _ = lens.handle(.camera(look: 1, .shared(true)))
        #expect(lens.content.isShared && lens.content.spoken == "Mirror, FaceTime HD Camera is on, also in another app")
        _ = lens.handle(.pageWent)
        #expect(!lens.content.isShared)
    }

    /// Whatever happens in whatever order, a camera that runs was asked for on a page that is still there.
    @Test(arguments: 0..<200) func noOrderOfEventsLeavesTheCameraOn(seed: Int) {
        var random = SplitMix64(seed: UInt64(seed)), lens = MirrorLens()
        var isThere = false, wasPressed = false, press = 0
        /// The looks whose camera a real one would have on.
        var running: Set<Int> = []
        for _ in 0..<300 {
            let look = max(1, (lens.look ?? 1) - Int.random(in: 0...1, using: &random))
            let reports: [MirrorLens.Report] = [.asking, .starts(lid, among: [lid, desk]), .shows, .shared(.random(using: &random)), .cameras([lid]), .failed(.silent), .failed(.noCamera), .lapsed]
            let event: MirrorLens.Event
            switch Int.random(in: 0..<11, using: &random) {
            case 0...1:
                (isThere, wasPressed, event) = (false, false, .pageWent)
            case 2:
                // As the island says it again and again, with the press that led there.
                (isThere, event) = (true, .pageIsThere(press: press == 0 ? nil : press))
            case 3:
                press += 1
                (isThere, wasPressed, event) = (true, true, .pageIsThere(press: press))
            case 4:
                wasPressed = wasPressed || isThere
                event = .pressed
            case 5: event = .chose(["desk", "lid"].randomElement(using: &random)!)
            case 6: event = .camerasChanged
            default: event = .camera(look: look, reports.randomElement(using: &random)!)
            }
            for effect in lens.handle(event) {
                switch effect {
                case .start(let look, _): running.insert(look)
                case .stop(let look): running.remove(look)
                case .list(let look): #expect(running.contains(look))
                }
            }
            #expect(running.count <= 1 && running.first == lens.look, "after \(event)")
            if !running.isEmpty { #expect(isThere && wasPressed, "on without a page, after \(event)") }
            if case .open = lens.content.sight { #expect(!running.isEmpty) }
        }
    }

    @Test func theLeaseEndsWithoutAnAnswer() {
        var lease = MirrorLease(at: 10)
        #expect(!lease.isOver(at: 12.5))
        #expect(lease.isOver(at: 12.6))
        lease.extend(at: 12)
        #expect(!lease.isOver(at: 14.5))
        // An answer that was under way for long does not shorten it.
        lease.extend(at: 11)
        #expect(!lease.isOver(at: 14.5) && lease.isOver(at: 14.6))
    }
}

@Suite("The mirror's page in the island")
struct MirrorPageTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let mirror = Activity(id: IslandModel.mirrorID, source: "mirror", priority: .background, content: .mirror(MirrorContent()), startedAt: .distantPast)
    private let vitals = Activity(id: IslandModel.vitalsID, source: "vitals", priority: .background, content: .vitals, startedAt: .distantPast)

    private func model() -> IslandModel {
        var model = IslandModel()
        for activity in [mirror, vitals] { _ = model.reduce(.upsert(activity, alert: false), now: now) }
        return model
    }

    @Test func onlyAPressCounts() {
        var model = model()
        _ = model.reduce(.command(.expand), now: now)
        #expect(model.pagePress == nil)
        _ = model.reduce(.selectPage(.activity(IslandModel.mirrorID)), now: now)
        #expect(model.pagePress == 1 && model.expansion.page == .activity(IslandModel.mirrorID))
        // News of any kind leaves it as it is.
        _ = model.reduce(.upsert(mirror, alert: false), now: now)
        _ = model.reduce(.pointerEntered, now: now)
        #expect(model.pagePress == 1)
        _ = model.reduce(.selectPage(.activity(IslandModel.mirrorID)), now: now)
        #expect(model.pagePress == 2)
        // There and back with the arrow keys.
        _ = model.reduce(.stepPage(forward: true), now: now)
        #expect(model.pagePress == nil)
        _ = model.reduce(.stepPage(forward: false), now: now)
        #expect(model.expansion.page == .activity(IslandModel.mirrorID) && model.pagePress == nil)
    }

    @Test func itsShortcutCountsAndClosingEndsIt() {
        var model = model()
        _ = model.reduce(.pageShortcut(.activity(IslandModel.mirrorID)), now: now)
        #expect(model.pagePress == 1)
        _ = model.reduce(.pageShortcut(.activity(IslandModel.mirrorID)), now: now)
        #expect(!model.isExpanded && model.pagePress == nil)
    }

    /// Coming back by itself would offer a camera to somebody who only wanted the time of a song.
    @Test func theIslandDoesNotComeBackToItByItself() {
        var model = model()
        _ = model.reduce(.command(.expand), now: now)
        _ = model.reduce(.selectPage(.activity(IslandModel.vitalsID)), now: now)
        _ = model.reduce(.selectPage(.activity(IslandModel.mirrorID)), now: now)
        _ = model.reduce(.command(.collapse), now: now)
        _ = model.reduce(.command(.expand), now: now + 10)
        #expect(model.expansion.page == .activity(IslandModel.vitalsID))
    }

    @Test func itNeverShowsOnTheClosedIsland() {
        #expect(!mirror.showsWhenClosed && !mirror.canFloat)
        #expect(model().presentation.kind == .dormant)
    }
}
