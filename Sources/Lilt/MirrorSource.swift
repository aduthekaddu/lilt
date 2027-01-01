import AppKit
import AVFoundation
import LiltCore
import Observation
import os

/// What the mirror needs of the Mac's cameras. Everything is called on the camera's own queue, since macOS can take a
/// second for any of it. Tests put cameras of their own in its place.
protocol CameraHardware: Sendable {
    func access() -> CameraAccess
    /// Shows macOS's question. The answer comes on any thread.
    func ask(_ answer: @escaping @Sendable (Bool) -> Void)
    /// Every camera that is connected, and the one macOS would take.
    func cameras() -> (all: [MirrorCamera], preferred: String?)
    /// Gets everything ready to show this camera, with the picture still empty. Nothing is on yet.
    func prepare(_ camera: MirrorCamera, isChosen: Bool, tell: @escaping @Sendable (MirrorLens.Report) -> Void) -> CALayer?
    /// Turns it on. Returns once it runs, or has failed to.
    func turnOn() -> Bool
    /// Turns it off and lets go of it. Returns once it is off. Safe to repeat.
    func turnOff()
}

enum CameraAccess: Sendable {
    case granted, notAsked, refused, restricted, unavailable

    var fault: MirrorFault? {
        switch self {
        case .granted, .notAsked: nil
        case .refused: .refused
        case .restricted: .restricted
        case .unavailable: .unavailable
        }
    }
}

/// Works the camera for one look at a time, on a queue of its own.
final class CameraRunner: @unchecked Sendable {
    /// The page a look is for.
    struct Page: Sendable {
        var report: @MainActor @Sendable (MirrorLens.Report) -> Void
        var show: @MainActor @Sendable (CALayer) -> Void
        /// Asked while the camera is on (`MirrorLease`).
        var isStillThere: @MainActor @Sendable () -> Bool
    }

    private let queue = DispatchQueue(label: "dev.lilt.mirror", qos: .userInitiated)
    private let hardware: CameraHardware
    private let clock: @Sendable () -> TimeInterval
    /// The look that is wanted. The main thread writes it at once, so a camera that has yet to start stays off, however
    /// long the queue was busy.
    private let wanted = OSAllocatedUnfairLock<Int?>(initialState: nil)
    // These belong to the queue.
    private var lease: MirrorLease?
    /// When the camera started, until its first picture comes.
    private var waitsSince: TimeInterval?
    private var hasPicture = false
    private var watch: DispatchSourceTimer?
    private let asksEvery: TimeInterval
    /// A camera that runs for this long without a picture gives none.
    private static let patience: TimeInterval = 5

    init(_ hardware: CameraHardware, asksEvery: TimeInterval = MirrorLease.asksEvery,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        (self.hardware, self.asksEvery, self.clock) = (hardware, asksEvery, clock)
    }

    func start(_ look: Int, camera: String?, for page: Page) {
        wanted.withLock { $0 = look }
        queue.async { self.begin(look, camera, page) }
    }

    /// `done` hears how long it took until the camera was off.
    func stop(_ look: Int, done: @escaping @MainActor @Sendable (TimeInterval) -> Void) {
        wanted.withLock { if $0 == look { $0 = nil } }
        let asked = clock()
        queue.async {
            // Another look may have been asked for since. It lets go of this camera before it takes its own.
            if self.wanted.withLock({ $0 }) == nil { self.turnOff() }
            let took = self.clock() - asked
            onMain { done(took) }
        }
    }

    /// `tell` hears what there is to choose from while this look is on.
    func list(_ look: Int, tell: @escaping @MainActor @Sendable ([MirrorCamera]) -> Void) {
        queue.async {
            guard self.isWanted(look) else { return }
            let all = self.hardware.cameras().all
            onMain { tell(all) }
        }
    }

    private func isWanted(_ look: Int) -> Bool { wanted.withLock { $0 } == look }

    private func begin(_ look: Int, _ camera: String?, _ page: Page) {
        guard isWanted(look) else { return }
        // The camera of the look before, if the user took another one.
        turnOff()
        let access = hardware.access()
        if let fault = access.fault { return onMain { page.report(.failed(fault)) } }
        guard access == .notAsked else { return open(look, camera, page) }
        onMain { page.report(.asking) }
        hardware.ask { isGranted in
            self.queue.async { if isGranted { self.open(look, camera, page) } else { onMain { page.report(.failed(.refused)) } } }
        }
    }

    private func open(_ look: Int, _ id: String?, _ page: Page) {
        guard isWanted(look) else { return }
        let (all, preferred) = hardware.cameras()
        guard let camera = all.first(where: { $0.id == id ?? preferred }) ?? all.first else { return onMain { page.report(.failed(.noCamera)) } }
        guard let layer = hardware.prepare(camera, isChosen: id != nil, tell: { report in self.queue.async { self.pass(report, look, page) } }) else {
            turnOff()
            return onMain { page.report(.failed(.silent)) }
        }
        let picture = Picture(layer: layer)
        onMain {
            page.report(.starts(camera, among: all))
            page.show(picture.layer)
        }
        // macOS takes its time to start a camera, and nothing stops it half way. So this is the last look at the page.
        guard isWanted(look) else { return turnOff() }
        guard hardware.turnOn() else {
            turnOff()
            return onMain { page.report(.failed(.silent)) }
        }
        guard isWanted(look) else { return turnOff() }
        lease = MirrorLease(at: clock())
        if !hasPicture { waitsSince = clock() }
        let watch = DispatchSource.makeTimerSource(queue: queue)
        watch.setEventHandler { [weak self] in self?.lookAfter(look, page) }
        watch.schedule(deadline: .now() + asksEvery, repeating: asksEvery, leeway: .milliseconds(Int(asksEvery * 100)))
        watch.activate()
        self.watch = watch
    }

    /// What the camera says by itself.
    private func pass(_ report: MirrorLens.Report, _ look: Int, _ page: Page) {
        guard isWanted(look) else { return }
        if report == .shows { (hasPicture, waitsSince) = (true, nil) }
        onMain { page.report(report) }
    }

    /// Whether the page is still there is the main thread's to say. Without an answer the camera goes off by itself.
    private func lookAfter(_ look: Int, _ page: Page) {
        guard isWanted(look), let lease, !lease.isOver(at: clock()) else { return lapse(look, page) }
        if let waitsSince, clock() - waitsSince > Self.patience {
            turnOff()
            return onMain { page.report(.failed(.silent)) }
        }
        onMain {
            let isThere = page.isStillThere()
            self.queue.async { if isThere, self.isWanted(look) { self.lease?.extend(at: self.clock()) } else { self.lapse(look, page) } }
        }
    }

    private func lapse(_ look: Int, _ page: Page) {
        // A look that is over has been turned off, and the camera may be another one's by now.
        guard isWanted(look), lease != nil else { return }
        turnOff()
        onMain { page.report(.lapsed) }
    }

    private func turnOff() {
        watch?.cancel()
        (watch, lease, waitsSince, hasPicture) = (nil, nil, nil, false)
        hardware.turnOff()
    }
}

/// A layer on its way from the camera's queue to the page.
private struct Picture: @unchecked Sendable { let layer: CALayer }

private func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(work) }
}

/// What the mirror's page draws that is not in the island's state.
@MainActor
@Observable
final class MirrorStage {
    /// The camera's picture, already the way a mirror shows it.
    fileprivate(set) var picture: CALayer?
    /// Turned around, so that words can be read. A mirror again the next time.
    var showsAsOthersSee = false

    init(picture: CALayer? = nil) { self.picture = picture }
}

/// The camera mirror. It is a page among the others while its part is on, and has the camera only as `MirrorLens` allows.
@MainActor
final class MirrorSource: ActivitySource, ActionHandling {
    static let source = "mirror"

    let stage = MirrorStage()
    /// The camera Lilt has on now, by macOS's name for it, from before it starts until it is off. For whoever shows
    /// which apps use a camera: this one is the mirror, and the user is looking at it.
    private(set) var heldCamera: String? { didSet { if heldCamera != oldValue { onHeldCamera?(heldCamera) } } }
    var onHeldCamera: ((String?) -> Void)?
    /// Whether the page is in front where somebody can see it, looked at anew.
    var isPageThere: () -> Bool = { false }
    /// macOS's question came up (true) or is answered. The island waits for it.
    var onAsking: (Bool) -> Void = { _ in }
    /// How long the camera took to go off the last time.
    private(set) var lastTurnedOffIn: TimeInterval?

    private let runner: CameraRunner
    private var lens = MirrorLens()
    private var host: ActivityHost?
    private var observers: [NSObjectProtocol] = []

    init(_ runner: CameraRunner = CameraRunner(MacCameras())) { self.runner = runner }

    func start(_ host: ActivityHost) {
        self.host = host
        publish()
    }

    func stop() {
        send(.pageWent)
        host?.end(IslandModel.mirrorID)
        host = nil
    }

    /// The island changed, or can be seen again or no longer. `press` is the one that led to the page.
    func pageIsThere(_ isThere: Bool, press: Int?) {
        guard host != nil else { return }
        send(isThere ? .pageIsThere(press: press) : .pageWent)
    }

    func perform(_ action: String, on id: ActivityID) {
        switch action {
        case MirrorContent.look.id: send(.pressed)
        case MirrorContent.allow.id: NSWorkspace.shared.open(Self.cameraSettings)
        default: break
        }
    }

    func dismiss(_ id: ActivityID) {}

    private static let cameraSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!

    /// The cameras to choose from, with the one in use checked.
    func menu() -> (menu: NSMenu, target: AnyObject) {
        let target = CameraMenuTarget { [weak self] in self?.send(.chose($0)) }
        let menu = NSMenu()
        for camera in lens.content.cameras {
            let item = NSMenuItem(title: camera.name, action: #selector(CameraMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = camera.id
            item.image = NSImage(systemSymbolName: camera.symbol, accessibilityDescription: nil)
            item.state = camera.id == heldCamera ? .on : .off
            menu.addItem(item)
        }
        return (menu, target)
    }

    // MARK: - The lens

    private func send(_ event: MirrorLens.Event) {
        let before = lens.content
        for effect in lens.handle(event) {
            switch effect {
            case .start(let look, let camera): turnOn(look, camera)
            case .stop(let look): turnOff(look)
            case .list(let look): runner.list(look) { [weak self] in self?.send(.camera(look: look, .cameras($0))) }
            }
        }
        let after = lens.content
        guard after != before else { return }
        if (before.sight == .asking) != (after.sight == .asking) { onAsking(after.sight == .asking) }
        if case .shut = after.sight { stage.showsAsOthersSee = false }
        watchForCameras(lens.look != nil || after.sight == .fault(.noCamera))
        publish()
    }

    private func turnOn(_ look: Int, _ camera: String?) {
        runner.start(look, camera: camera, for: .init(report: { [weak self] report in
            guard let self else { return }
            if case .starts(let camera, _) = report, self.lens.look == look { self.heldCamera = camera.id }
            self.send(.camera(look: look, report))
        }, show: { [weak self] picture in
            if let self, self.lens.look == look { self.stage.picture = picture }
        }, isStillThere: { [weak self] in
            guard let self else { return false }
            return self.lens.look == look && self.isPageThere()
        }))
    }

    private func turnOff(_ look: Int) {
        runner.stop(look) { [weak self] seconds in
            guard let self, self.lens.look == nil else { return }
            self.heldCamera = nil
            self.stage.picture = nil
            self.lastTurnedOffIn = seconds
        }
    }

    private func publish() {
        host?.upsert(Activity(id: IslandModel.mirrorID, source: Self.source, priority: .background, content: .mirror(lens.content),
                              // Among the last pages, before the vitals.
                              startedAt: .distantPast + 1))
    }

    private func watchForCameras(_ on: Bool) {
        guard on == observers.isEmpty else { return }
        guard on else {
            observers.forEach(NotificationCenter.default.removeObserver)
            return observers = []
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let gone = name == AVCaptureDevice.wasDisconnectedNotification ? (note.object as? AVCaptureDevice)?.uniqueID : nil
                MainActor.assumeIsolated { self?.camerasChanged(gone: gone) }
            })
        }
    }

    private func camerasChanged(gone: String?) {
        if let gone, gone == heldCamera, let look = lens.look { send(.camera(look: look, .failed(.noCamera))) }
        // With another one connected, that one takes its place.
        send(.camerasChanged)
    }
}

/// Receives the menu's choice; menu items need an Objective-C target.
private final class CameraMenuTarget: NSObject {
    let onChoose: (String) -> Void

    init(onChoose: @escaping (String) -> Void) { self.onChoose = onChoose }

    @objc func choose(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onChoose(id) }
    }
}

// MARK: - The Mac's own

/// AVFoundation's cameras. Its session belongs to the camera's queue (`CameraRunner`), and so does everything here.
final class MacCameras: CameraHardware, @unchecked Sendable {
    private var session: AVCaptureSession?
    private var layer: AVCaptureVideoPreviewLayer?
    private var sharing: NSKeyValueObservation?
    private var first: FirstPicture?
    private var faults: NSObjectProtocol?

    func access() -> CameraAccess {
        // Without the words for its question macOS ends an app that asks.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        case .restricted: return .restricted
        case .denied: return .refused
        @unknown default: return .refused
        }
    }

    func ask(_ answer: @escaping @Sendable (Bool) -> Void) { AVCaptureDevice.requestAccess(for: .video, completionHandler: answer) }

    func cameras() -> (all: [MirrorCamera], preferred: String?) {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
        // One that is connected but away, such as an iPhone that lies face up, gives no picture.
        return (found.filter { !$0.isSuspended }.map(Self.camera), AVCaptureDevice.systemPreferredCamera?.uniqueID)
    }

    private static func camera(_ device: AVCaptureDevice) -> MirrorCamera {
        // "bltn", as in IOKit's audio types.
        let isBuiltIn = device.transportType == 0x626C_746E
        return MirrorCamera(id: device.uniqueID, name: device.localizedName, kind: device.isContinuityCamera ? .phone : isBuiltIn ? .builtIn : .external)
    }

    func prepare(_ camera: MirrorCamera, isChosen: Bool, tell: @escaping @Sendable (MirrorLens.Report) -> Void) -> CALayer? {
        guard let device = AVCaptureDevice(uniqueID: camera.id), let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        // macOS keeps the choice for this app, and goes back to it when the camera is connected again.
        if isChosen { AVCaptureDevice.userPreferredCamera = device }
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input) else { return nil }
        session.addInput(input)
        // Sharp at twice the size of the page, and less work for the camera than all it has.
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        // macOS does not say when the layer has something to show. A second way out of the camera does.
        let output = AVCaptureVideoDataOutput(), first = FirstPicture { tell(.shows) }
        if session.canAddOutput(output) {
            output.setSampleBufferDelegate(first, queue: first.queue)
            session.addOutput(output)
        } else {
            tell(.shows)
        }
        session.commitConfiguration()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        (self.session, self.layer, self.first) = (session, layer, first)
        sharing = device.observe(\.isInUseByAnotherApplication, options: [.initial, .new]) { device, _ in tell(.shared(device.isInUseByAnotherApplication)) }
        faults = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { _ in tell(.failed(.silent)) }
        return layer
    }

    func turnOn() -> Bool {
        session?.startRunning()
        return session?.isRunning == true
    }

    func turnOff() {
        sharing?.invalidate()
        (sharing, first) = (nil, nil)
        faults.map(NotificationCenter.default.removeObserver)
        faults = nil
        guard let session else { return }
        session.stopRunning()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        layer?.session = nil
        (self.session, layer) = (nil, nil)
    }
}

/// Says once that a picture came, and takes no other. It looks at nothing in it.
private final class FirstPicture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "dev.lilt.mirror.first")
    private var came: (() -> Void)?

    init(_ came: @escaping () -> Void) { self.came = came }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Rather than to switch the connection off, which can make the picture on the page stop for a moment.
        (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
        came?()
        came = nil
    }
}
