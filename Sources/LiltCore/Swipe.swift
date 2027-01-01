import Foundation

/// Something two fingers slide through the open island, one after the other.
public protocol SwipedPage: Hashable, Sendable {
    static var axis: SwipeAxis { get }
}

public enum SwipeAxis: Sendable { case sideways, upright }

extension ExpandedPage: SwipedPage { public static var axis: SwipeAxis { .sideways } }
extension AgentSessionKey: SwipedPage { public static var axis: SwipeAxis { .upright } }

public typealias PageSwipe = Swipe<ExpandedPage>
/// Slides from one agent to the next on the agents' page.
public typealias AgentSwipe = Swipe<AgentSessionKey>

public enum SwipeTouch: Equatable, Sendable {
    /// Two fingers began to scroll. `drawn` is the offset the front page is drawn at, which counts
    /// when they catch one that was settling, and `distance` is how far apart the pages are, in points.
    case began(drawn: Double, distance: Double, at: TimeInterval)
    /// They moved the page by this many points, right and down.
    case moved(x: Double, y: Double, at: TimeInterval)
    case lifted(at: TimeInterval)
    /// macOS took the gesture away, or something else needs the island.
    case cancelled
}

/// A two-finger gesture on the open island, and the pages it slides along their axis.
///
/// The page in front follows the fingers once they have clearly gone along the axis. When they lift, the
/// island turns to the page beside it or stays, and the page then in front glides to its place.
///
/// Distances are in pages: 1 is as far as a page has to go to make room for the next one. Offsets
/// are how far right of its place, or below it, the front page is. Only a hold and a glide have one, and
/// both always end, so pages at rest cannot be half slid.
public enum Swipe<Page: SwipedPage>: Equatable, Sendable {
    public typealias Touch = SwipeTouch
    public typealias Glide = SwipeGlide

    /// Every page is in its place. Fingers may be down, but their gesture is over or went another way.
    case idle
    /// Two fingers hold the page, and move it once they have gone along the axis.
    case held(Grip)
    /// The fingers have lifted and the front page is on its way to its place.
    case settling(Settle)

    /// How far the fingers go before their direction counts, in points.
    static var slack: Double { 10 }
    /// A gesture is the pages' when it goes this many times further along the axis than across it.
    static var straightness: Double { 1.5 }
    /// Letting go past this much of a page turns to the next one.
    static var turningPoint: Double { 1.0 / 3 }
    /// Letting go at this speed, in points per second, turns the page whatever its offset ...
    static var flickSpeed: Double { 500 }
    /// ... once the fingers have gone this far, in points.
    static var flickTravel: Double { 30 }
    /// Speed is measured over this long. Fingers that rested longer before they lifted had none.
    static var speedWindow: TimeInterval { 0.08 }
    /// Fingers that say nothing for this long have lifted, and the event that said so was lost.
    static var patience: TimeInterval { 3 }
    /// How long the pages wait in their places after a glide, so a late last frame is still drawn.
    static var landing: TimeInterval { 0.1 }

    /// The page in front, unless every page is at rest.
    public var page: Page? {
        switch self {
        case .idle: nil
        case .held(let grip): grip.page
        case .settling(let settle): settle.page
        }
    }

    public var isHeld: Bool {
        if case .held = self { return true }
        return false
    }

    /// Whether the fingers have hold of the page and move it.
    public var isSliding: Bool {
        if case .held(let grip) = self { return grip.isSliding }
        return false
    }

    /// The front page's offset, and the other pages in view by their place: -1 is the page before the
    /// front one and 1 the page after it. While it settles the offset is the one it settles from. Nil when
    /// the front page is in its place, also between fingers that have not moved it.
    var view: (offset: Double, beside: [Int: Page])? {
        switch self {
        case .idle: nil
        case .held(let grip): grip.offset == 0 ? nil : (grip.offset, Self.inView(grip.beside, at: grip.offset))
        case .settling(let settle): (settle.glide.offset, settle.beside)
        }
    }

    /// The pages beside the one in front, whether or not they are in view.
    var beside: [Page] {
        switch self {
        case .idle: []
        case .held(let grip): Array(grip.beside.values)
        case .settling(let settle): Array(settle.beside.values)
        }
    }

    /// The only way the fingers change it. `front` is the page the island is on and `pages` are all of
    /// them, in order. Afterwards `page` is the page to be on.
    public mutating func take(_ touch: Touch, front: Page, pages: [Page], now: Date) {
        switch (self, touch) {
        case (_, .began(let drawn, let distance, let time)):
            var beside: [Int: Page] = [:]
            if case .settling(let settle) = self { beside = settle.beside }
            if let index = pages.firstIndex(of: front) {
                // The second page on each side shows when fingers pull the first one past its place.
                for place in [-1, 1, -2, 2] where beside[place] == nil && pages.indices.contains(index + place) {
                    // The order can have changed since the page in view took its place.
                    if !beside.values.contains(pages[index + place]) { beside[place] = pages[index + place] }
                }
            }
            self = .held(Grip(page: front, beside: beside, drawn: self == .idle ? 0 : drawn, distance: max(1, distance), at: time, now: now))
        case (.held(var grip), .moved(let x, let y, let time)):
            switch Page.axis {
            case .sideways: grip.move(x, across: y, at: time, now: now)
            case .upright: grip.move(y, across: x, at: time, now: now)
            }
            if grip.wentElsewhere {
                letGo(of: grip)
            } else {
                self = .held(grip)
            }
        case (.held(let grip), .lifted(let time)):
            letGo(of: grip, turning: grip.turn(at: time), velocity: grip.velocity(at: time))
        case (.held(let grip), .cancelled):
            letGo(of: grip)
        case (.idle, _), (.settling, _):
            break
        }
    }

    /// The hold's silence or the glide's time is over. Returns how long to wait before asking again,
    /// or nil when there is nothing to wait for.
    mutating func timeRanOut(now: Date) -> TimeInterval? {
        switch self {
        case .idle:
            break
        case .held(let grip):
            let quiet = now.timeIntervalSince(grip.heardAt)
            // A negative interval means the clock went backwards.
            if (0..<Self.patience).contains(quiet) { return Self.patience - quiet }
            letGo(of: grip)
        case .settling:
            self = .idle
        }
        return nil
    }

    /// Forgets the pages that are gone, and all of it when the island is on another page. Fingers lose their hold when
    /// the page they were pulling in is gone, but not when it is the page after that.
    mutating func keep(only pages: [Page], front: Page?) {
        guard page != nil, page == front else {
            self = .idle
            return
        }
        switch self {
        case .idle:
            break
        case .held(var grip):
            let gone = grip.beside.filter { !pages.contains($0.value) }
            guard !gone.isEmpty else { return }
            let offset = grip.offset
            grip.beside = grip.beside.filter { pages.contains($0.value) }
            if Self.inView(gone.filter { abs($0.key) == 1 }, at: offset).isEmpty {
                self = .held(grip)
            } else {
                settle(on: grip.page, beside: grip.beside, from: offset)
            }
        case .settling(let settle):
            self = .settling(Settle(page: settle.page, beside: settle.beside.filter { pages.contains($0.value) }, glide: settle.glide))
        }
    }

    /// Turns to a page that was chosen in another way, such as by its button. It glides in from the side it is on.
    /// `drawn` is the offset the front page is drawn at.
    mutating func turn(to page: Page, from front: Page, drawn: Double, pages: [Page]) {
        guard let new = pages.firstIndex(of: page), let old = pages.firstIndex(of: front), new != old else { return }
        // The front page goes one place before or after the new one, and what was beside it goes along.
        let place = old < new ? -1 : 1
        var beside: [Int: Page] = [:]
        if case .settling(let settle) = self { for (other, page) in settle.beside { beside[other + place] = page } }
        beside = beside.filter { $0.key != 0 && $0.value != page }
        beside[place] = front
        settle(on: page, beside: beside, from: drawn - Double(place))
    }

    private mutating func letGo(of grip: Grip, turning place: Int = 0, velocity: Double = 0) {
        guard let page = place == 0 ? grip.page : grip.beside[place] else { return }
        // Places are counted from the page in front, so turning moves all of them.
        var beside: [Int: Page] = [:]
        for (other, page) in grip.beside where other != place { beside[other - place] = page }
        if place != 0 { beside[-place] = grip.page }
        let offset = grip.offset + Double(place)
        // Less than half a point: the page is there, and has no way left to glide.
        let isThere = abs(offset) < 0.001
        if isThere, place == 0 {
            self = .idle
        } else {
            settle(on: page, beside: beside, from: offset, velocity: isThere ? 0 : velocity)
        }
    }

    private mutating func settle(on page: Page, beside: [Int: Page], from offset: Double, velocity: Double = 0) {
        self = .settling(Settle(page: page, beside: Self.inView(beside, at: offset), glide: Glide(offset: offset, velocity: velocity)))
    }

    private static func inView(_ beside: [Int: Page], at offset: Double) -> [Int: Page] {
        beside.filter { abs(Double($0.key) + offset) < 1 }
    }

    // MARK: - Holding

    /// The pages in the fingers' hold.
    public struct Grip: Equatable, Sendable {
        let page: Page
        fileprivate(set) var beside: [Int: Page]
        fileprivate(set) var heardAt: Date
        /// How far the fingers had pulled the page when they came down: nothing, unless they caught it settling.
        private let start: Double
        private let distance: Double
        /// Where the fingers are along the axis and across it, in points from where they came down.
        private var travel = 0.0, drift = 0.0
        /// Where they were when they had clearly gone along the axis. The page follows from there.
        private var origin: Double?
        /// The last `speedWindow` of their movement.
        private var marks: [Mark]

        private struct Mark: Equatable {
            var time: TimeInterval
            var travel: Double
        }

        fileprivate init(page: Page, beside: [Int: Page], drawn: Double, distance: Double, at time: TimeInterval, now: Date) {
            self.page = page
            self.beside = beside
            self.distance = distance
            heardAt = now
            marks = [Mark(time: time, travel: 0)]
            start = Self.pull(for: drawn, beside: beside)
        }

        fileprivate var offset: Double { offset(at: travel) }

        fileprivate var isSliding: Bool { origin != nil }

        /// They went another way, so the gesture is not the pages'.
        fileprivate var wentElsewhere: Bool { origin == nil && hypot(travel, drift) >= Swipe.slack }

        fileprivate mutating func move(_ along: Double, across: Double, at time: TimeInterval, now: Date) {
            travel += along
            drift += across
            heardAt = now
            if origin == nil, hypot(travel, drift) >= Swipe.slack, abs(travel) > Swipe.straightness * abs(drift) {
                // The page starts from its place, not `slack` points away from it.
                origin = max(-Swipe.slack, min(Swipe.slack, travel))
            }
            marks.append(Mark(time: time, travel: travel))
            marks.removeAll { time - $0.time > Swipe.speedWindow }
        }

        /// The place of the page to turn to when the fingers lift: -1, 1, or 0 to stay.
        fileprivate func turn(at time: TimeInterval) -> Int {
            // Fingers that went right, or down, bring the page before this one.
            let place = travel > 0 ? -1 : 1
            guard origin != nil, beside[place] != nil else { return 0 }
            let speed = speed(at: time) { $0 }
            let isFast = abs(speed) >= Swipe.flickSpeed
            if isFast, (speed > 0) != (travel > 0) { return 0 }
            // A page they caught on its way back can be past the turning point after a short pull.
            let isFlick = isFast && abs(travel) >= Swipe.flickTravel
            return isFlick || offset * Double(-place) > Swipe.turningPoint ? place : 0
        }

        /// How fast the page was moving as the fingers lifted, in pages per second.
        fileprivate func velocity(at time: TimeInterval) -> Double {
            speed(at: time) { offset(at: $0) }
        }

        private func speed(at time: TimeInterval, of position: (Double) -> Double) -> Double {
            guard origin != nil, let first = marks.first, let last = marks.last, last.time > first.time,
                  time - last.time <= Swipe.speedWindow else { return 0 }
            return (position(last.travel) - position(first.travel)) / (last.time - first.time)
        }

        private func offset(at travel: Double) -> Double {
            let pull = start + (origin.map { travel - $0 } ?? 0) / distance
            let free = Self.free(pull, beside: beside)
            return abs(pull) <= free ? pull : copysign(free + Self.band(abs(pull) - free), pull)
        }

        /// The pull that draws the page at `offset`.
        private static func pull(for offset: Double, beside: [Int: Page]) -> Double {
            let free = free(offset, beside: beside)
            return abs(offset) <= free ? offset : copysign(free + unband(abs(offset) - free), offset)
        }

        /// How far the page follows the fingers one to one: until the page beside it is in its place, or
        /// not at all when there is none. After that it follows like a rubber band.
        private static func free(_ pull: Double, beside: [Int: Page]) -> Double {
            beside[pull > 0 ? -1 : 1] == nil ? 0 : 1
        }

        /// iOS's rubber band: half speed at first, and never a whole page.
        private static func band(_ pull: Double) -> Double { 1 - 1 / (0.55 * pull + 1) }
        private static func unband(_ offset: Double) -> Double { (1 / (1 - min(offset, 0.9)) - 1) / 0.55 }
    }

    // MARK: - Settling

    public struct Settle: Equatable, Sendable {
        public let page: Page
        let beside: [Int: Page]
        public let glide: Glide
    }
}

/// The way from where the fingers let go to the page's place. It starts at the fingers' speed,
/// never passes the place, and lands on it standing still.
///
/// It is a cubic, not a spring: a spring strong enough to land this soon pulls hardest at the start,
/// and threw a page that was dragged slowly ahead at four times the fingers' speed.
public struct SwipeGlide: Equatable, Sendable {
    public let offset: Double
    /// In pages per second.
    public let velocity: Double
    public let duration: TimeInterval

    static let longest: TimeInterval = 0.4

    public init(offset: Double, velocity: Double) {
        self.offset = offset
        self.velocity = velocity
        // Fast fingers get there sooner. Any longer and the page would pass its place.
        duration = offset * velocity < 0 ? min(Self.longest, 3 * abs(offset / velocity)) : Self.longest
    }

    public func offset(at time: TimeInterval) -> Double {
        guard time < duration else { return 0 }
        let t = max(0, time) / duration
        return (1 - t) * (1 - t) * (offset * (1 + 2 * t) + velocity * duration * t)
    }
}

/// The pages sliding through the open island.
public struct PageSlide: Equatable, Sendable {
    /// A page beside the front one: -1 is its place before it and 1 after it.
    public struct Page: Equatable, Sendable {
        public var page: ExpandedPage
        public var activity: Activity?
        /// The second of two activities side by side.
        public var secondary: Activity?
        public var place: Int

        public init(page: ExpandedPage, activity: Activity?, secondary: Activity? = nil, place: Int) {
            self.page = page
            self.activity = activity
            self.secondary = secondary
            self.place = place
        }
    }

    /// How far right of its place the front page is, in pages. The model gives where a glide began, and
    /// `PageSwipe.Glide` says how it goes on.
    public var offset: Double
    public var beside: [Page]
}

/// The agents sliding through their page, up or down.
public struct AgentSlide: Equatable, Sendable {
    /// How far below its place the agent in view is, in places.
    public var offset: Double
    /// The agents beside it: -1 is the place above it and 1 the one below.
    public var beside: [Int: AgentSessionKey]

    public init(offset: Double, beside: [Int: AgentSessionKey] = [:]) {
        self.offset = offset
        self.beside = beside
    }

    /// How much of the way between two places this agent's card fills: 1 when it is in the middle of the page.
    /// The last one keeps all of it when it is pulled further.
    public func share(of agent: AgentSessionKey, front: AgentSessionKey) -> Double {
        let step = offset > 0 ? -1 : 1, passed = Int(abs(offset)), way = abs(offset) - Double(passed)
        let leaving = passed == 0 ? front : beside[passed * step], coming = beside[(passed + 1) * step]
        return agent == coming ? way : agent == leaving ? (coming == nil ? 1 : 1 - way) : 0
    }
}
