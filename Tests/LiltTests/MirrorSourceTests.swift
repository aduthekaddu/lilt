import AppKit
import AVFoundation
import LiltCore
import os
import Testing
@testable import Lilt

/// Cameras that only count. Their calls come from the mirror's own queue.
private final class FakeCameras: CameraHardware, @unchecked Sendable {
    struct State {
        var access = CameraAccess.granted
        var all = [MirrorCamera(id: "lid", name: "FaceTime HD Camera", kind: .builtIn), MirrorCamera(id: "desk", name: "Desk Camera", kind: .external)]
        var works = true
        var isOn = false, starts = 0
        /// The camera that is ready, and who hears about it.
        var ready: MirrorCamera?
        var tell: (@Sendable (MirrorLens.Report) -> Void)?
        var answer: (@Sendable (Bool) -> Void)?
        var wasOnMainThread = false
    }

    let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let gate = DispatchSemaphore(value: 1)
    /// Keeps the camera busy while it starts, until `letGo`.
    func hold() { gate.wait() }
    func letGo() { gate.signal() }

    subscript<Value>(_ path: KeyPath<State, Value>) -> Value { state.withLockUnchecked { $0[keyPath: path] } }

    private func note(_ change: (inout State) -> Void) {
        let isMain = Thread.isMainThread
        state.withLockUnchecked {
            if isMain { $0.wasOnMainThread = true }
            change(&$0)
        }
    }

    func access() -> CameraAccess { self[\.access] }
    func ask(_ answer: @escaping @Sendable (Bool) -> Void) { note { $0.answer = answer } }
    func cameras() -> (all: [MirrorCamera], preferred: String?) { (self[\.all], "lid") }
    func prepare(_ camera: MirrorCamera, isChosen: Bool, tell: @escaping @Sendable (MirrorLens.Report) -> Void) -> CALayer? {
        note { ($0.ready, $0.tell) = (camera, tell) }
        return CALayer()
    }
    func turnOn() -> Bool {
        gate.wait()
        defer { gate.signal() }
        note { if $0.works { ($0.isOn, $0.starts) = (true, $0.starts + 1) } }
        return self[\.works]
    }
    func turnOff() { note { ($0.isOn, $0.ready, $0.tell) = (false, nil, nil) } }
}

/// The mirror with the island around it: what the user does to the island decides about the camera.
@MainActor
@Suite("The mirror's camera", .timeLimit(.minutes(1)))
struct MirrorSourceTests {
    private let cameras = FakeCameras()
    private let clock = OSAllocatedUnfairLock(initialState: 100.0)
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let mirror: MirrorSource
    private let host: ActivityHost

    init() {
        let clock = clock
        mirror = MirrorSource(CameraRunner(cameras, asksEvery: 0.02) { clock.withLock { $0 } })
        host = ActivityHost(controller: controller)
        mirror.start(host)
        // As the app does, with an island that is never covered.
        controller.onModelChange = { [mirror] in mirror.pageIsThere($0.isInFront(IslandModel.mirrorID), press: $0.pagePress) }
        mirror.isPageThere = { [controller] in controller.model.isInFront(IslandModel.mirrorID) }
    }

    private var sight: MirrorContent.Sight? {
        if case .mirror(let content)? = controller.model.activities[IslandModel.mirrorID]?.content { content.sight } else { nil }
    }

    private func open() async {
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID)))
        #expect(await until { cameras[\.isOn] && mirror.stage.picture != nil })
        cameras[\.tell]?(.shows)
        #expect(await until { sight == .open(cameras[\.all][0]) })
    }

    @Test func itIsOnOnlyWhileThePageIsThere() async {
        #expect(sight == .shut && cameras[\.starts] == 0)
        await open()
        #expect(mirror.heldCamera == "lid")
        controller.send(.command(.collapse))
        #expect(sight == .shut)
        #expect(await until { !cameras[\.isOn] && mirror.heldCamera == nil })
        #expect(mirror.stage.picture == nil && mirror.lastTurnedOffIn != nil)
        #expect(!cameras[\.wasOnMainThread], "macOS can take a second for any of it.")
    }

    @Test(arguments: [IslandEvent.selectPage(.home), .escape, .clickedOutside, .swipe(.up), .suppress(.asleep, true), .suppress(.fullscreen, true), .suppress(.userHidden, true), .stepPage(forward: true), .end(IslandModel.mirrorID)])
    func whateverTakesThePageAwayTurnsItOff(_ event: IslandEvent) async {
        await open()
        controller.send(event)
        #expect(await until { !cameras[\.isOn] && mirror.heldCamera == nil })
    }

    /// Nobody pressed anything since the Mac went to sleep.
    @Test func itStaysOffWhenTheMacWakesUp() async throws {
        await open()
        controller.send(.suppress(.asleep, true))
        #expect(await until { !cameras[\.isOn] })
        controller.send(.suppress(.asleep, false))
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID), closes: false))
        controller.send(.suppress(.asleep, true))
        controller.send(.suppress(.asleep, false))
        try await Task.sleep(for: .milliseconds(60))
        #expect(!cameras[\.isOn] && sight == .shut)
    }

    @Test func turningThePartOffTurnsItOffToo() async {
        await open()
        mirror.stop()
        #expect(sight == nil)
        #expect(await until { !cameras[\.isOn] })
        mirror.pageIsThere(true, press: 99)
        #expect(cameras[\.starts] == 1)
    }

    /// macOS takes its time to start a camera, and the user may be gone by then.
    @Test func aPageThatGoesWhileTheCameraStartsLeavesItOff() async {
        cameras.hold()
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID)))
        #expect(await until { cameras[\.ready] != nil })
        controller.send(.command(.collapse))
        cameras.letGo()
        #expect(await until { cameras[\.ready] == nil && mirror.heldCamera == nil })
        #expect(!cameras[\.isOn] && sight == .shut)
    }

    @Test func itAsksOnceSomebodyLooksAndTakesALateYesForNothing() async throws {
        cameras.state.withLockUnchecked { $0.access = .notAsked }
        var asking: [Bool] = []
        mirror.onAsking = { asking.append($0) }
        #expect(cameras[\.answer] == nil)
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID)))
        #expect(await until { cameras[\.answer] != nil && sight == .asking })
        #expect(asking == [true])
        controller.send(.command(.collapse))
        #expect(asking == [true, false])
        cameras[\.answer]?(true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(cameras[\.starts] == 0 && sight == .shut)
    }

    @Test func aNoIsSaidAndOffersTheSettings() async {
        cameras.state.withLockUnchecked { $0.access = .notAsked }
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID)))
        #expect(await until { cameras[\.answer] != nil })
        cameras[\.answer]?(false)
        #expect(await until { sight == .fault(.refused) })
        #expect(controller.model.activities[IslandModel.mirrorID]?.actions == [MirrorContent.allow, MirrorContent.lookAgain])
    }

    @Test func aCameraThatGivesNothingCanBeTriedAgain() async {
        cameras.state.withLockUnchecked { $0.works = false }
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID)))
        #expect(await until { sight == .fault(.silent) })
        cameras.state.withLockUnchecked { $0.works = true }
        mirror.perform(MirrorContent.lookAgain.id, on: IslandModel.mirrorID)
        #expect(await until { cameras[\.isOn] })
    }

    /// It runs, and nothing comes: a lid that is closed, or a camera that another app has to itself.
    @Test func aCameraWithoutAPictureIsGivenUp() async {
        controller.send(.pageShortcut(.activity(IslandModel.mirrorID)))
        #expect(await until { cameras[\.isOn] && sight == .opening })
        // The page answers all the while, so the lease does not end.
        for _ in 0..<4 {
            clock.withLock { $0 += 1.5 }
            _ = await until(looks: 8) { false }
        }
        #expect(await until { !cameras[\.isOn] && sight == .fault(.silent) })
    }

    @Test func anotherCameraFromTheMenuTakesOver() async throws {
        await open()
        let (menu, target) = mirror.menu()
        #expect(menu.items.map(\.title) == ["FaceTime HD Camera", "Desk Camera"] && menu.items.map(\.state) == [.on, .off])
        _ = target.perform(menu.items[1].action, with: menu.items[1])
        #expect(await until { cameras[\.ready]?.id == "desk" && cameras[\.isOn] && mirror.heldCamera == "desk" })
        #expect(cameras[\.starts] == 2)
    }

    /// A camera that is plugged in shows in the menu at once, and one that left is no longer offered.
    @Test func theMenuFollowsWhatIsConnected() async {
        await open()
        cameras.state.withLockUnchecked { $0.all.append(MirrorCamera(id: "phone", name: "Phone", kind: .phone)) }
        NotificationCenter.default.post(name: AVCaptureDevice.wasConnectedNotification, object: nil)
        #expect(await until { mirror.menu().menu.items.count == 3 })
        cameras.state.withLockUnchecked { $0.all.removeLast(2) }
        NotificationCenter.default.post(name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        #expect(await until { mirror.menu().menu.items.count == 1 })
        #expect(cameras[\.isOn] && cameras[\.starts] == 1 && sight == .open(cameras[\.all][0]))
    }

    /// Nobody said that the page went. The camera asks by itself, and finds out.
    @Test func aPageThatWentUnnoticedEndsTheLook() async {
        await open()
        mirror.isPageThere = { false }
        #expect(await until { !cameras[\.isOn] && sight == .shut })
    }

    /// The main thread hangs, so nobody can close anything or answer. The camera's queue goes on by itself.
    @Test func aMainThreadThatHangsDoesNotKeepItOn() async {
        await open()
        let deadline = Date() + 5
        while cameras[\.isOn], Date() < deadline {
            clock.withLock { $0 += 0.1 }
            usleep(5000)
        }
        #expect(!cameras[\.isOn])
        #expect(await until { sight == .shut && mirror.heldCamera == nil })
    }

    @Test func itIsAMirrorAgainTheNextTime() async {
        await open()
        mirror.stage.showsAsOthersSee = true
        controller.send(.command(.collapse))
        #expect(!mirror.stage.showsAsOthersSee)
    }
}
