import Foundation

// A piece is an activity that was pulled out of the island and floats in a window of its own.
//
// Points here have their y going down, as in `IslandGeometry`. The app turns the screen's around.

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: Double) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    var length: Double { hypot(x, y) }
    /// Its direction, or straight down for a point that has none.
    var direction: CGPoint { length > 0.001 ? self * (1 / length) : CGPoint(x: 0, y: 1) }
}

/// The lower edge of the notch, or of what the island shows there, between its round corners. Necks start on it.
public struct NotchEdge: Equatable, Sendable {
    public var left: Double, right: Double, y: Double
    /// Only the display with the island can catch a piece.
    let display: CGRect
    /// A neck needs this much of the edge on either side.
    static let room = 34.0

    /// The island catches pieces along this edge on its own display.
    public init(left: Double, right: Double, y: Double, display: CGRect) {
        self.display = display
        (self.left, self.right, self.y) = (left, right, y)
    }

    /// Where a neck to `point` starts. It slides along the edge with the piece.
    func anchor(for point: CGPoint) -> CGPoint {
        let room = min(Self.room, (right - left) / 2)
        return CGPoint(x: min(max(point.x, left + room), right - room), y: y)
    }

    /// The island is not there, so nothing comes near it.
    public static let nowhere = NotchEdge(left: 0, right: 0, y: -100_000, display: .null)

    /// How far a point is from the notch. Points above the edge are in it, or beside it.
    func distance(of point: CGPoint) -> Double {
        guard display.contains(point) else { return .infinity }
        return (CGPoint(x: point.x, y: max(point.y, y)) - anchor(for: point)).length
    }
}

/// Where a piece is and what holds it, from the first pull at the notch until it is back in there.
///
/// The place is always a base that the state gives (under the hand, short of the hand while the neck pulls back,
/// where it rests, in the notch) plus what is left of the way there, which runs out on one of Lilt's springs. A new
/// state keeps the place and the speed and only starts a new rest of the way. So a piece can be caught, thrown or
/// torn off at any moment, and never jumps.
public struct PieceMotion: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// In the hand, and a neck still ties it to the notch: let go, it goes back in.
        case tied
        /// In the hand, and free.
        case held
        /// On its way to where it rests, or there.
        case placed(CGPoint)
        /// On its way into the notch.
        case homing
    }

    /// The hand has to go this far for the neck to part. Far enough that no click and no slip of the hand gets there.
    public static let breakLength = 118.0
    /// A free piece that the hand brings this close to the notch is tied again. Much less than `breakLength`, so it
    /// does not flicker between the two.
    public static let joinLength = 58.0
    /// How far the piece stays behind the hand just before the neck parts.
    static let lag = 30.0
    /// What a piece keeps of its speed when the hand catches it, at most.
    static let catchSpeed = 1500.0
    /// From here on the notch bulges towards a piece that comes near.
    static let bulgeLength = 128.0
    /// The radius of a whole drop, and the share of it that is left in the notch.
    public static let dropRadius = 30.0
    static let seed = 0.42

    public private(set) var state: State
    /// The middle of the drop's place. A larger form stands around it (`PieceForm`).
    public private(set) var center: CGPoint
    public private(set) var velocity = CGPoint.zero
    /// The size of the drop, 1 when it is whole.
    public private(set) var scale: Double
    public private(set) var neck = PieceNeck()
    public private(set) var edge: NotchEdge
    public var motion: MotionSystem

    /// The hand, from where the piece hangs in it.
    private var hand: CGPoint
    private var handVelocity = CGPoint.zero
    private var grip = CGPoint.zero
    /// How far from the notch the pull began. Not 0 for a piece pulled out of an open page.
    private var start: Double
    private var rest = CGPoint.zero
    private var restVelocity = CGPoint.zero
    private var scaleVelocity = 0.0

    /// An activity comes out of the notch: the hand took hold of it at `press`.
    public init(pulledAt press: CGPoint, from edge: NotchEdge, motion: MotionSystem) {
        self.edge = edge
        self.motion = motion
        state = .tied
        hand = press
        center = press
        scale = Self.seed
        start = edge.display.contains(press) ? max(0, edge.distance(of: press) - Self.joinLength) : 0
        rest = center - base(state)
        neck.tie()
    }

    /// An activity that already floats, at rest.
    public init(restingAt place: CGPoint, near edge: NotchEdge, motion: MotionSystem) {
        self.edge = edge
        self.motion = motion
        state = .placed(place)
        hand = place
        center = place
        scale = 1
        start = 0
    }

    public var isInHand: Bool { state == .tied || state == .held }

    /// Whether nothing moves any more, so that no frame has to be drawn.
    public var isSettled: Bool {
        guard case .placed = state else { return false }
        return rest.length < 0.1 && restVelocity.length < 2 && abs(scale - 1) < 0.002 && neck.isGone
    }

    /// Whether a piece on its way home is so far in that the island has it.
    public var isSwallowed: Bool { state == .homing && (center - home).length < 9 }

    // MARK: - What the hand does

    /// The hand takes hold of the piece, also in the middle of its way.
    public mutating func grab(at point: CGPoint) {
        hand = point
        handVelocity = .zero
        grip = center - point
        start = 0
        // Caught at full speed it would shoot far past the hand.
        velocity = velocity * min(1, Self.catchSpeed / max(1, velocity.length))
        change(to: distance(of: point) < Self.joinLength ? .tied : .held)
        if state == .tied, !neck.isTied { neck.tie() }
    }

    public mutating func move(to point: CGPoint) { pending = point }
    private var pending: CGPoint?

    /// Lets go. Where it goes next is `PieceLanding`'s to say.
    public mutating func place(at point: CGPoint) { change(to: .placed(point)) }
    public mutating func sendHome() { change(to: .homing) }

    /// A drop is smaller than what the hand may have held, so it comes under the hand.
    public mutating func shortenGrip(to length: Double) {
        guard grip.length > length else { return }
        let before = base(state)
        grip = grip.direction * length
        rest = rest + before - base(state)
    }

    /// The island changed its shape, or is gone. The piece stays where it is and goes on from there.
    public mutating func notchMoved(to new: NotchEdge) {
        guard new != edge else { return }
        edge = new
        rest = center - base(state)
    }

    // MARK: - Time

    public enum Change: Equatable, Sendable { case parted, joined }

    /// Moves everything on by `time` seconds. Tells when the neck parts or the notch takes hold again.
    public mutating func advance(by time: TimeInterval) -> Change? {
        guard time > 0 else { return nil }
        if let pending, isInHand {
            // A little inertia: one uneven report from the trackpad must not decide a throw.
            let speed = (pending - hand) * (1 / time), share = 1 - exp(-time / 0.035)
            handVelocity = handVelocity + (speed - handVelocity) * share
            hand = pending
        }
        let change = tie()
        let old = center, spring = self.spring
        let x = spring.released(offset: rest.x, velocity: restVelocity.x, after: time)
        let y = spring.released(offset: rest.y, velocity: restVelocity.y, after: time)
        rest = CGPoint(x: x.offset, y: y.offset)
        restVelocity = CGPoint(x: x.velocity, y: y.velocity)
        center = base(state) + rest
        velocity = isInHand ? (center - old) * (1 / time) : restVelocity
        let whole = size(at: distance(of: center))
        let grown = motion.spring(.micro).released(offset: scale - whole, velocity: scaleVelocity, after: time)
        (scale, scaleVelocity) = (max(0.05, whole + grown.offset), grown.velocity)
        neck.advance(by: time, from: anchor, to: state == .held ? hand : center, radius: radius, bulge: bulge, motion: motion)
        return change
    }

    public var radius: Double { scale * Self.dropRadius }

    /// Where it hangs in the hand, for Reduce Motion: no neck pulls it back there.
    public var heldCenter: CGPoint { hand + grip }

    /// How fast the hand threw it, for `PieceLanding`.
    public var throwVelocity: CGPoint { isInHand ? handVelocity : velocity }

    /// How far the neck is stretched, from 0 to 1, where it parts.
    public var stretch: Double { min(1, distance(of: center) / (Self.breakLength + start - Self.lag)) }

    private var travel: Double { max(0, distance(of: hand + grip) - start) }

    private func distance(of point: CGPoint) -> Double { edge.distance(of: point) }

    /// Where the neck starts.
    public var anchor: CGPoint { edge.anchor(for: center) }

    /// In the notch, out of sight behind the island.
    private var home: CGPoint { CGPoint(x: anchor.x, y: edge.y - Self.dropRadius * Self.seed - 3) }

    private mutating func tie() -> Change? {
        switch state {
        case .tied where !edge.display.contains(hand) || travel > Self.breakLength:
            neck.part(from: anchor, to: center, radius: radius)
            change(to: .held)
            return .parted
        // The hand decides, not the piece: it may hold a card by its far end.
        case .held where distance(of: hand) < Self.joinLength:
            start = 0
            change(to: .tied)
            neck.tie()
            return .joined
        case .homing where !neck.isTied && distance(of: center) < Self.joinLength:
            neck.tie()
            return nil
        default:
            return nil
        }
    }

    /// Keeps the place and the speed, and starts a new rest of the way.
    private mutating func change(to new: State) {
        if case .placed = new { neck.letGo() }
        state = new
        rest = center - base(new)
        restVelocity = velocity - (isInHand ? handVelocity : .zero)
    }

    private func base(_ state: State) -> CGPoint {
        switch state {
        case .held: return hand + grip
        case .tied:
            // It comes out of the edge, and only then swings under a hand that is beside the notch.
            var point = hand + grip
            let anchor = edge.anchor(for: point).x, out = min(1, max(0, (point.y - edge.y) / 60))
            point.x = anchor + (point.x - anchor) * out * out * (3 - 2 * out)
            // The neck pulls back, the more the longer it is.
            let share = min(1, travel / Self.breakLength)
            return point - (point - edge.anchor(for: point)).direction * (Self.lag * share * share)
        case .placed(let place): return place
        case .homing: return home
        }
    }

    private var spring: SpringSpec {
        switch state {
        case .tied: motion.spring(.follow)
        // What springs into the hand as the neck parts.
        case .held: motion.spring(.micro)
        case .placed: motion.spring(.shift)
        case .homing: motion.spring(.close)
        }
    }

    /// The material is in the island, and goes into the drop as it comes out.
    private func size(at distance: Double) -> Double {
        guard state == .tied || state == .homing else { return 1 }
        let share = min(1, max(0, distance / (Self.breakLength * 0.72)))
        return Self.seed + (1 - Self.seed) * share * (2 - share)
    }

    /// The notch reaches out for a piece that the hand brings back or that flies home.
    private var bulge: Double {
        guard state == .held || state == .homing, !motion.reduceMotion else { return 0 }
        let share = min(1, max(0, (Self.bulgeLength - distance(of: state == .held ? hand : center)) / (Self.bulgeLength - Self.joinLength)))
        return 22 * share * (0.4 + 0.6 * share)
    }
}

/// What ties a piece to the notch: one neck, or the two ends of one that has parted.
public struct PieceNeck: Equatable, Sendable {
    private struct End: Equatable, Sendable {
        var length = 0.0, velocity = 0.0
        mutating func advance(to target: Double, on spring: SpringSpec, by time: TimeInterval) {
            let next = spring.released(offset: length - target, velocity: velocity, after: time)
            (length, velocity) = (max(0, target + next.offset), next.velocity)
        }
    }

    public private(set) var isTied = false
    /// How much of its width the neck has. It starts as a thread when the notch takes hold.
    private var openness = End()
    /// How far the notch's end and the piece's end stand out.
    private var upper = End(), lower = End()
    private var side = CGPoint(x: 0, y: 1)

    var isGone: Bool { !isTied && upper.length < 0.2 && lower.length < 0.2 && abs(upper.velocity) < 2 && abs(lower.velocity) < 2 }

    mutating func tie() {
        isTied = true
        openness = End(length: 0.25)
        (upper, lower) = (End(), End())
    }

    mutating func letGo() { isTied = false }

    mutating func part(from anchor: CGPoint, to center: CGPoint, radius: Double) {
        isTied = false
        side = (center - anchor).direction
        let gap = max(0, (center - anchor).length - radius)
        (upper, lower) = (End(length: gap * 0.55), End(length: gap * 0.45))
    }

    mutating func advance(by time: TimeInterval, from anchor: CGPoint, to center: CGPoint, radius: Double, bulge: Double, motion: MotionSystem) {
        if isTied {
            openness.advance(to: 1, on: motion.spring(.micro), by: time)
        } else {
            if bulge > 0 { side = (center - anchor).direction }
            upper.advance(to: bulge, on: motion.spring(.micro), by: time)
            lower.advance(to: 0, on: motion.spring(.follow), by: time)
        }
    }

    public enum Step: Equatable, Sendable {
        case move(CGPoint), line(CGPoint), curve(CGPoint, CGPoint, CGPoint)
    }

    /// What to fill at the notch, in black like the island and the piece, which both cover its ends: the neck, or the
    /// end of it that the notch kept.
    public func outline(from edge: NotchEdge, to center: CGPoint, radius: Double, stretch: Double) -> [Step]? {
        let anchor = edge.anchor(for: center)
        if isTied { return neck(from: anchor, on: edge, to: center, radius: radius, stretch: stretch) }
        return upper.length > 0.3 ? end(at: anchor, on: edge, towards: side, length: upper.length) : nil
    }

    /// The end that the piece kept. It goes with it, however far.
    public func tail(from edge: NotchEdge, at center: CGPoint, radius: Double) -> [Step]? {
        guard !isTied, lower.length > 0.3 else { return nil }
        return tail(at: center, radius: radius, towards: (edge.anchor(for: center) - center).direction, length: lower.length)
    }

    /// A drop that hangs from an edge: on either side one round hollow touches both the edge and the drop. The
    /// hollows are as large as leaves the neck its waist between them. Nil while the drop is in the notch.
    private func neck(from anchor: CGPoint, on edge: NotchEdge, to center: CGPoint, radius: Double, stretch: Double) -> [Step]? {
        let way = center - anchor, height = way.length
        guard center.y + radius > anchor.y else { return nil }
        // One that is half in the notch and beside the anchor touches the edge by itself.
        let depth = center.y < anchor.y ? center.y - anchor.y : height
        guard depth > radius || abs(way.x) < 6 || way.y > abs(way.x) * 0.3 else { return nil }
        // One about to come off hangs by a thread.
        let thin = 1 - min(1, max(0, stretch))
        let waist = max(1.6, openness.length * radius * (0.05 + 0.95 * thin * thin.squareRoot()))
        // From (waist + hollow)² + (depth - hollow)² = (radius + hollow)².
        let sum = radius + depth - waist
        let under = sum * sum - (waist * waist - radius * radius + depth * depth)
        let hollow = max(7 * openness.length, under > 0 ? sum - under.squareRoot() : sum)
        let reach = max(0, (radius + hollow) * (radius + hollow) - (depth - hollow) * (depth - hollow)).squareRoot()
        let middle = reach - hollow
        let bend = asin(min(1, max(-1, (depth - hollow) / (radius + hollow))))
        // Upright at the edge, and along the way to the drop below the hollows.
        let down = depth > 0 ? way.direction : CGPoint(x: 0, y: 1), across = CGPoint(x: down.y, y: -down.x)
        func below(_ x: Double, _ y: Double) -> CGPoint { anchor + across * x + down * y }
        let round = 0.5523 * hollow, short = 4 / 3 * tan(bend / 4) * hollow
        func side(_ sign: Double) -> (edge: CGPoint, start: CGPoint, narrow: CGPoint, waist: CGPoint, wide: CGPoint, near: CGPoint, drop: CGPoint) {
            let limit = sign < 0 ? anchor.x - edge.left : edge.right - anchor.x
            let out = min(reach, limit)
            let drop = (x: reach - cos(bend) * hollow, y: hollow + sin(bend) * hollow)
            return (CGPoint(x: anchor.x + sign * out, y: anchor.y - 1), CGPoint(x: anchor.x + sign * max(middle, out - round), y: anchor.y),
                    below(sign * middle, hollow - round), below(sign * middle, hollow), below(sign * middle, hollow + short),
                    below(sign * (drop.x - sin(bend) * short), drop.y - cos(bend) * short), below(sign * drop.x, drop.y))
        }
        let (a, b) = (side(-1), side(1))
        return [.move(a.edge), .curve(a.start, a.narrow, a.waist), .curve(a.wide, a.near, a.drop), .line(center), .line(b.drop),
                .curve(b.near, b.wide, b.waist), .curve(b.narrow, b.start, b.edge)]
    }

    /// What stands out from the notch: a soft hill that ends in a round tip.
    private func end(at anchor: CGPoint, on edge: NotchEdge, towards way: CGPoint, length: Double) -> [Step] {
        let tip = anchor + way * length
        let width = 16 + length * 0.5
        let left = min(anchor.x - edge.left, width), right = min(edge.right - anchor.x, width)
        let across = CGPoint(x: -way.y, y: way.x), round = min(9, 26 / max(1, length / 6) + 1.6)
        return [
            .move(CGPoint(x: anchor.x - left, y: anchor.y - 1)),
            .curve(CGPoint(x: anchor.x - left * 0.35, y: anchor.y - 1), tip + across * round, tip),
            .curve(tip - across * round, CGPoint(x: anchor.x + right * 0.35, y: anchor.y - 1), CGPoint(x: anchor.x + right, y: anchor.y - 1)),
        ]
    }

    /// What stands out from the piece, as from a drop that falls.
    private func tail(at center: CGPoint, radius: Double, towards way: CGPoint, length: Double) -> [Step] {
        let across = CGPoint(x: -way.y, y: way.x), tip = center + way * (radius + length)
        let angle = 50 * Double.pi / 180
        let foot = center + way * (radius * cos(angle)), out = across * (radius * sin(angle))
        let along = way * sin(angle), inwards = across * cos(angle)
        let bend = length * 0.45 + radius * 0.2
        return [
            .move(foot + out),
            .curve(foot + out + (along - inwards) * bend, tip - way * (length * 0.45) + across * 1.4, tip),
            .curve(tip - way * (length * 0.45) - across * 1.4, foot - out + (along + inwards) * bend, foot - out),
            .line(center),
        ]
    }
}
