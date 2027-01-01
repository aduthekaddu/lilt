import Foundation

/// A camera the mirror can show.
public struct MirrorCamera: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: Sendable { case builtIn, external, phone }

    /// macOS's own name for it. It stays the same from one connection to the next.
    public var id: String
    public var name: String
    public var kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    public var symbol: String {
        switch kind {
        case .builtIn: "laptopcomputer"
        case .external: "web.camera"
        case .phone: "iphone"
        }
    }
}

/// Why a mirror that was asked for shows no picture.
public enum MirrorFault: Equatable, Sendable {
    /// The user said no, now or earlier.
    case refused
    /// Whoever manages this Mac turned cameras off.
    case restricted
    /// Lilt runs without its app bundle, and macOS would end it if it asked.
    case unavailable
    case noCamera
    /// It is there and gives no picture.
    case silent
}

/// The mirror's page: a shutter, and what is behind it.
public struct MirrorContent: Equatable, Sendable {
    public enum Sight: Equatable, Sendable {
        /// Nobody asked to look. The camera is off.
        case shut
        /// macOS asks the user whether Lilt may.
        case asking
        /// The camera starts. Its first picture opens the shutter.
        case opening
        case open(MirrorCamera)
        case fault(MirrorFault)
    }

    public var sight: Sight
    /// What the user can choose from. Filled once one was looked through.
    public var cameras: [MirrorCamera]
    /// Another app has the same camera on, so its light stays on when the mirror closes.
    public var isShared: Bool

    public init(sight: Sight = .shut, cameras: [MirrorCamera] = [], isShared: Bool = false) {
        self.sight = sight
        self.cameras = cameras
        self.isShared = isShared
    }

    public static let look = ActivityAction(id: "mirror.look", title: "Turn On Camera", symbol: "camera.fill")
    public static let lookAgain = ActivityAction(id: "mirror.look", title: "Try Again", symbol: "arrow.clockwise")
    public static let allow = ActivityAction(id: "mirror.allow", title: "Open System Settings", symbol: "gearshape.fill")

    public var actions: [ActivityAction] {
        switch sight {
        case .shut: [Self.look]
        // macOS does not say when the user changes their mind in its settings.
        case .fault(.refused): [Self.allow, Self.lookAgain]
        case .fault(.silent): [Self.lookAgain]
        // A camera that is connected shows by itself.
        case .fault(.noCamera), .fault(.restricted), .fault(.unavailable), .asking, .opening, .open: []
        }
    }

    /// What the page says in place of a picture.
    public var words: (title: String, detail: String)? {
        switch sight {
        case .shut, .opening, .open: nil
        case .asking: ("macOS asks you first", "The mirror opens once you allow the camera.")
        case .fault(.refused): ("Lilt may not use the camera", "Allow it under Camera in Privacy & Security.")
        case .fault(.restricted): ("Cameras are turned off on this Mac", "Whoever manages it can turn them on.")
        case .fault(.unavailable): ("This build can’t use the camera", "Use the app bundle from make app.")
        case .fault(.noCamera): ("No camera", "Connect one and it shows here.")
        case .fault(.silent): ("The camera gives no picture", "Another app may have it to itself.")
        }
    }

    /// What VoiceOver reads for the whole frame.
    public var spoken: String {
        switch sight {
        case .shut: "Mirror, the camera is off"
        case .opening: "Mirror, the camera starts"
        case .open(let camera): "Mirror, \(camera.name) is on" + (isShared ? ", also in another app" : "")
        case .asking, .fault: words.map { "\($0.title). \($0.detail)" } ?? "Mirror"
        }
    }
}

/// Decides when the mirror's camera is on.
///
/// There is one rule, and every change goes through `handle`, so it cannot be got round: the camera is on only while
/// the mirror's page is in front and somebody can see it, and only after a press that asked for it there. So two fingers
/// that go past the page, an island that opens on it by itself and a Mac that wakes up turn no light on. Whatever takes
/// the page away ends the look in the same step: another page, a closing island, a fullscreen app, sleep or a locked
/// screen. Coming back takes another press.
///
/// Each look has a number. What the camera reports carries the number it was started with, so a camera that answers
/// late cannot open the shutter of a look that is over.
public struct MirrorLens: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// Another page, a closed island, or nobody who could see it.
        case pageWent
        /// The page is in front. `press` is the press on its button, its tool on Home or its shortcut that led there
        /// (`IslandModel.pagePress`), or nil if the user slid to it or the island opened on it.
        case pageIsThere(press: Int?)
        /// The button on the shutter.
        case pressed
        /// The user took another camera from the menu.
        case chose(String)
        case camera(look: Int, Report)
        /// A camera was connected or left.
        case camerasChanged
    }

    /// What the camera says of the look it was started for.
    public enum Report: Equatable, Sendable {
        case asking
        /// It starts, and these are there to choose from.
        case starts(MirrorCamera, among: [MirrorCamera])
        /// One was connected or left while it is on.
        case cameras([MirrorCamera])
        /// The first picture is on screen.
        case shows
        case shared(Bool)
        case failed(MirrorFault)
        /// Nobody confirmed for a while that the page is still there, so it went off by itself (`MirrorLease`).
        case lapsed
    }

    public enum Effect: Equatable, Sendable {
        /// Turns on this camera, or the one macOS prefers.
        case start(look: Int, camera: String?)
        /// Reports what there is to choose from now.
        case list(look: Int)
        case stop(look: Int)
    }

    public private(set) var content = MirrorContent()
    /// The look that may have the camera on, from before it is asked to start until it is told to stop.
    public private(set) var look: Int?
    private var isThere = false
    /// The user asked to look since the page came. A camera that is connected now may turn on.
    private var wasAsked = false
    /// The press that was answered last, which turns nothing on a second time.
    private var lastPress: Int?
    private var lastLook = 0
    private var camera: MirrorCamera?

    public init() {}

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .pageWent:
            (isThere, wasAsked) = (false, false)
            return shut()

        case .pageIsThere(let press):
            isThere = true
            guard let press, press != lastPress else { return [] }
            lastPress = press
            return look == nil ? start() : []

        case .pressed:
            return isThere && look == nil ? start() : []

        case .chose(let id):
            guard look != nil, content.cameras.contains(where: { $0.id == id }), id != camera?.id else { return [] }
            return end() + start(id)

        case .camera(let number, let report):
            return number == look ? heard(report) : []

        case .camerasChanged:
            if let look { return [.list(look: look)] }
            // The one that was missing may have come.
            return wasAsked && content.sight == .fault(.noCamera) ? start() : []
        }
    }

    private mutating func heard(_ report: Report) -> [Effect] {
        switch report {
        case .asking:
            content.sight = .asking
        case .starts(let camera, let cameras):
            self.camera = camera
            (content.sight, content.cameras) = (.opening, cameras)
        case .cameras(let cameras):
            content.cameras = cameras
        case .shows:
            guard let camera, content.sight == .opening else { return [] }
            content.sight = .open(camera)
        case .shared(let isShared):
            content.isShared = isShared
        case .failed(let fault):
            let effects = end()
            content = MirrorContent(sight: .fault(fault))
            return effects
        case .lapsed:
            return shut()
        }
        return []
    }

    private mutating func start(_ id: String? = nil) -> [Effect] {
        lastLook += 1
        (look, wasAsked, camera) = (lastLook, true, nil)
        content = MirrorContent(sight: .opening, cameras: content.cameras)
        return [.start(look: lastLook, camera: id)]
    }

    /// The camera goes off, whatever state it was in.
    private mutating func end() -> [Effect] {
        camera = nil
        content.isShared = false
        guard let ended = look else { return [] }
        look = nil
        return [.stop(look: ended)]
    }

    private mutating func shut() -> [Effect] {
        defer { content = MirrorContent() }
        return end()
    }
}

/// How long the camera stays on without hearing from the island.
///
/// The camera works on a queue of its own. While it is on, it asks the main thread once a second whether the page is
/// still there, and only an answer extends the lease. If the main thread hangs, or the page went without anybody telling
/// the camera, the lease ends and the camera turns itself off.
public struct MirrorLease: Equatable, Sendable {
    public static let asksEvery: TimeInterval = 1
    public static let length: TimeInterval = 2.5
    /// A camera that takes longer than this to go off after its page closed is worth a look.
    public static let mostToStop: TimeInterval = 0.2

    private var extended: TimeInterval

    /// Times are seconds of a clock that only goes forward.
    public init(at now: TimeInterval) { extended = now }

    public mutating func extend(at now: TimeInterval) { extended = max(extended, now) }

    public func isOver(at now: TimeInterval) -> Bool { now - extended > Self.length }
}
