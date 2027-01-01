import Foundation

/// The forms a piece takes. A click, a pinch or its menu changes it.
public enum PieceForm: String, Codable, Sendable, CaseIterable, Comparable {
    /// A disc: a cover, the time left, a face.
    case drop
    /// The words and the buttons.
    case card
    /// The cover alone, the time on a dial, all there is to see of an agent.
    case full

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// A piece's size and corners in one of its forms.
public struct PieceShape: Equatable, Sendable {
    public var width: Double, height: Double, radius: Double

    public init(width: Double, height: Double, radius: Double) {
        (self.width, self.height, self.radius) = (width, height, radius)
    }

    public static let drop = PieceShape(width: 2 * PieceMotion.dropRadius, height: 2 * PieceMotion.dropRadius, radius: PieceMotion.dropRadius)
    public static let card = PieceShape(width: 276, height: 84, radius: 26)
    /// The room beside what an agent's piece shows whole.
    public static let agentInset = (side: 22.0, top: 16.0, bottom: 16.0)
}

extension Activity {
    /// Whether it can leave the island. What passes by itself stays there, and so does what waits for an answer
    /// below the notch. Work on files stays too. The shelf, the clipboard and the vitals are places and not activities.
    public var canFloat: Bool {
        switch content {
        case .nowPlaying, .agents: true
        // A place, as the shelf is one.
        case .devices: false
        case .timer(let timer): !timer.isStopped
        case .generic: expiresAt == nil && !holdsPeek
        case .battery, .shelf, .clipboard, .vitals, .files: false
        }
    }

    /// There is only ever one of it, so it keeps its place outside the island: music that starts again is where it was.
    public static let standing: Set<ActivityID> = ["nowplaying", AgentLedger.activityID]

    public var pieceForms: [PieceForm] {
        if case .generic = content { [.drop, .card] } else { PieceForm.allCases }
    }

    public func pieceShape(_ form: PieceForm) -> PieceShape {
        switch (form, content) {
        case (.drop, _): .drop
        case (.full, .nowPlaying): PieceShape(width: 252, height: 252, radius: 32)
        case (.full, .timer): PieceShape(width: 216, height: 216, radius: 108)
        case (.full, .agents):
            PieceShape(width: IslandLayout.agentPage.width, height: IslandLayout.agentPage.body + PieceShape.agentInset.top + PieceShape.agentInset.bottom, radius: 32)
        default: .card
        }
    }
}

extension IslandModel {
    /// The activity that a hand pulls out of the island from this part of it, if it can leave. Two that are side by
    /// side each have their half.
    public func pullable(from part: Pointer, isLeadingHalf: Bool = true) -> ActivityID? {
        let activity: Activity? = switch (presentation, part) {
        case (.compact(_, let bubble, _), .onBubble), (.peek(_, let bubble, _), .onBubble): bubble
        case (.compact(_, _, let bubble), .onLeftBubble), (.peek(_, _, let bubble), .onLeftBubble): bubble
        case (.compact(let activity, _, _), .inside), (.peek(let activity, _, _), .inside): activity
        case (.expanded(_, let activity, let other), .inside): isLeadingHalf ? activity : other ?? activity
        default: nil
        }
        return activity.flatMap { $0.canFloat ? $0.id : nil }
    }
}

/// Where a piece rests: a share of the room that a display leaves it, from the left and from the top. 0 and 1 are
/// the edges, so a piece in a corner stays in the corner when the display, the Dock or the piece itself changes size.
public struct PiecePlace: Codable, Equatable, Sendable {
    /// Which display, by a name that outlives a restart.
    public var display: String
    public var x: Double, y: Double

    public init(display: String, x: Double, y: Double) {
        self.display = display
        self.x = x.isFinite ? min(1, max(0, x)) : 1
        self.y = y.isFinite ? min(1, max(0, y)) : 0
    }

    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        self.init(display: try saved.decode(String.self, forKey: .display), x: try saved.decode(Double.self, forKey: .x), y: try saved.decode(Double.self, forKey: .y))
    }

    /// How far the middle of a piece this large is from the middle of a drop in the same place. A drop in a corner
    /// opens away from it.
    public func offset(of shape: PieceShape) -> CGPoint {
        CGPoint(x: (0.5 - x) * (shape.width - PieceShape.drop.width), y: (0.5 - y) * (shape.height - PieceShape.drop.height))
    }
}

/// A display as pieces see it: what the menu bar and the Dock leave of it, with y going down.
public struct PieceRoom: Equatable, Sendable {
    public var display: String
    /// All of the display.
    public var bounds: CGRect
    public var frame: CGRect
    /// Between a piece and the edges.
    static let margin = 14.0

    public init(display: String, bounds: CGRect, frame: CGRect) {
        self.display = display
        self.bounds = bounds
        self.frame = frame
    }

    private var area: CGRect { frame.insetBy(dx: min(Self.margin, frame.width / 4), dy: min(Self.margin, frame.height / 4)) }

    /// The middle of a drop in this place.
    public func center(of place: PiecePlace) -> CGPoint {
        let drop = PieceShape.drop
        return CGPoint(x: area.minX + drop.width / 2 + place.x * max(0, area.width - drop.width),
                       y: area.minY + drop.height / 2 + place.y * max(0, area.height - drop.height))
    }

    /// The place where a piece has its middle nearest to `center`.
    func place(of center: CGPoint, _ shape: PieceShape, magnet: Double) -> PiecePlace {
        func share(_ middle: Double, _ start: Double, _ length: Double, _ size: Double) -> Double {
            let way = length - size, gone = middle - size / 2 - start
            guard way > 1 else { return 0.5 }
            return gone < magnet ? 0 : way - gone < magnet ? 1 : gone / way
        }
        return PiecePlace(display: display, x: share(center.x, area.minX, area.width, shape.width), y: share(center.y, area.minY, area.height, shape.height))
    }
}

/// Where a piece goes that the hand let go of.
public enum PieceLanding: Equatable, Sendable {
    case notch
    case place(PiecePlace)

    /// How long a thrown piece keeps its speed, in effect. It is where it would come to a stop.
    static let throwTime = 0.17
    /// An edge draws a piece that comes this close.
    public static let magnet = 64.0
    /// A throw, and not a hand that is still a little in motion.
    static let throwSpeed = 500.0

    /// - Parameters:
    ///   - center: The middle of the piece as it is, with its shape.
    ///   - hand: Where the hand is on it. A throw can be aimed with the pointer or with the piece.
    ///   - edge: The notch, if the island is there to take it.
    public init?(center: CGPoint, hand: CGPoint? = nil, shape: PieceShape, velocity: CGPoint, isTied: Bool, edge: NotchEdge?, rooms: [PieceRoom]) {
        let stop = center + velocity * Self.throwTime
        // The hand says on which display it is. A large piece held at its lower edge can reach past the top.
        if let edge, edge.display.contains(hand ?? center), isTied || [center, hand ?? center].contains(where: { Self.enters(edge, from: $0, to: $0 + velocity * Self.throwTime, speed: velocity.length) }) {
            self = .notch
            return
        }
        func distance(_ room: PieceRoom, _ point: CGPoint) -> Double { DragApproach.distance(from: point, to: room.bounds) }
        // It can be thrown to the next display, but not past all of them.
        guard let room = rooms.first(where: { $0.bounds.contains(stop) }) ?? rooms.min(by: { distance($0, center) < distance($1, center) }) else { return nil }
        self = .place(room.place(of: stop, shape, magnet: Self.magnet))
    }

    /// Whether a piece thrown from here gets to the notch. It has to go up to it, and fast: one thrown to a corner
    /// along the top passes by.
    private static func enters(_ edge: NotchEdge, from: CGPoint, to: CGPoint, speed: Double) -> Bool {
        guard speed > throwSpeed, to.y < from.y - 20 else { return false }
        // Where it would cross the notch's edge, if it kept its way.
        let share = (from.y - edge.y - 20) / (from.y - to.y)
        guard share < 2.6 else { return false }
        let x = from.x + (to.x - from.x) * max(0, share)
        return x > edge.left - 40 && x < edge.right + 40
    }
}

/// The pieces outside the island, as they are kept between launches.
public struct PieceBook: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// What it belongs to: the ID of a standing activity or of a script's, or when a timer was started.
        public var key: String
        public var place: PiecePlace
        public var form: PieceForm

        public init(key: String, place: PiecePlace, form: PieceForm) {
            (self.key, self.place, self.form) = (key, place, form)
        }
    }

    public private(set) var entries: [Entry] = []
    /// Enough for anyone, and a file that something else wrote cannot fill the memory.
    static let most = 24

    public init(_ entries: [Entry] = []) {
        for entry in entries.prefix(Self.most) { self[entry.key] = entry }
    }

    /// A saved list. What cannot be read of it is left out, one by one.
    public init(data: Data?) {
        struct Lenient: Decodable {
            let entry: Entry?
            init(from decoder: any Decoder) { entry = try? Entry(from: decoder) }
        }
        self.init(data.flatMap { try? JSONDecoder().decode([Lenient].self, from: $0) }?.compactMap(\.entry) ?? [])
    }

    public var data: Data? { try? JSONEncoder().encode(entries) }

    public subscript(key: String) -> Entry? {
        get { entries.first { $0.key == key } }
        set {
            if let index = entries.firstIndex(where: { $0.key == key }) {
                if let newValue { entries[index] = newValue } else { entries.remove(at: index) }
            } else if let newValue {
                entries.append(newValue)
                if entries.count > Self.most { entries.removeFirst() }
            }
        }
    }

    /// Timers get new IDs at every launch, and keep when they were started.
    public static func key(_ activity: Activity) -> String {
        if case .timer = activity.content { "timer@\(activity.startedAt.timeIntervalSinceReferenceDate)" } else { activity.id.rawValue }
    }
}

/// Keeps pieces that rest in the same place from lying on each other.
public enum PieceStack {
    static let gap = 10.0

    /// The middles of drops at rest, for pieces in the order they came. The first keeps its place, and one that
    /// would cover it lies above or below, towards the middle of the display.
    public static func centers(_ pieces: [(place: PiecePlace, shape: PieceShape)], in rooms: [PieceRoom], home: String) -> [CGPoint] {
        var taken: [CGRect] = []
        return pieces.map { piece in
            // A display that is gone lends its pieces to the island's, and gets them back.
            guard let room = rooms.first(where: { $0.display == piece.place.display }) ?? rooms.first(where: { $0.display == home }) ?? rooms.first
            else { return .zero }
            let center = room.center(of: piece.place), offset = piece.place.offset(of: piece.shape)
            let wanted = CGRect(x: center.x + offset.x - piece.shape.width / 2, y: center.y + offset.y - piece.shape.height / 2,
                                width: piece.shape.width, height: piece.shape.height)
            /// A stack grows towards the middle. When it fills the display, try beside it.
            func space() -> CGRect? {
                // A piece at the edge can be a hair over it, by the rounding of its place.
                let inside = room.frame.insetBy(dx: -1, dy: -1)
                let up = piece.place.y > 0.5
                let beside: [CGFloat] = taken.flatMap { [$0.minX - gap - wanted.width, $0.maxX + gap] }
                for x in [wanted.minX] + beside where x >= inside.minX && x + wanted.width <= inside.maxX {
                    for upwards in [up, !up] {
                        var frame = wanted
                        frame.origin.x = x
                        while inside.contains(frame) {
                            guard let other = taken.first(where: { $0.insetBy(dx: -1, dy: -1).intersects(frame) }) else { return frame }
                            frame.origin.y = upwards ? other.minY - gap - frame.height : other.maxY + gap
                        }
                    }
                }
                return nil
            }
            let frame = space() ?? wanted
            taken.append(frame)
            return CGPoint(x: center.x + frame.minX - wanted.minX, y: center.y + frame.minY - wanted.minY)
        }
    }
}
