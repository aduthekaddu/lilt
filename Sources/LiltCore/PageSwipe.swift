import Foundation

/// A two-finger sideways gesture on the open island, and the pages it slides.
///
/// The page in front follows the fingers once they have clearly gone sideways. When they lift, the
/// island turns to the page beside it or stays, and the page then in front glides to its place.
///
/// Distances are in pages: 1 is as far as a page has to go to make room for the next one. Offsets
/// are how far right of its place the front page is. Only a hold and a glide have one, and both
/// always end, so pages at rest cannot be half slid.
public enum PageSwipe: Equatable, Sendable {
    /// Every page is in its place. Fingers may be down, but their gesture is over or was not sideways.
    case idle
    /// Two fingers hold the page, and move it once they have gone sideways.
    case held(Grip)
    /// The fingers have lifted and the front page is on its way to its place.
    case settling(Settle)

    public enum Touch: Equatable, Sendable {
        /// Two fingers began to scroll. `drawn` is the offset the front page is drawn at, which counts
        /// when they catch one that was settling, and `pageWidth` is one page in points.
        case began(drawn: Double, pageWidth: Double, at: TimeInterval)
        /// They moved the page by this many points, right and down.
        case moved(x: Double, y: Double, at: TimeInterval)
        case lifted(at: TimeInterval)
        /// macOS took the gesture away, or something else needs the island.
        case cancelled
    }

    /// How far the fingers go before their direction counts, in points.
    static let slack = 10.0
    /// A gesture is sideways when it goes this many times further sideways than up or down.
    static let sideways = 1.5
    /// Letting go past this much of a page turns to the next one.
    static let turningPoint = 1.0 / 3
    /// Letting go at this speed, in points per second, turns the page whatever its offset ...
    static let flickSpeed = 500.0
    /// ... once the fingers have gone this far, in points.
    static let flickTravel = 30.0
    /// Speed is measured over this long. Fingers that rested longer before they lifted had none.
    static let speedWindow = 0.08
    /// Fingers that say nothing for this long have lifted, and the event that said so was lost.
    static let patience: TimeInterval = 3
    /// How long the pages wait in their places after a glide, so a late last frame is still drawn.
    static let landing: TimeInterval = 0.1

    /// The page in front, unless every page is at rest.
    public var page: ExpandedPage? {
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

    /// Whether the fingers have hold of the page and have gone sideways.
    var isSliding: Bool {
        if case .held(let grip) = self { return grip.isSliding }
        return false
    }

    /// The front page's offset, and the other pages in view by their place: -1 is the page before the
    /// front one and 1 the page after it. While it settles the offset is the one it settles from. Nil when
    /// the front page is in its place, also between fingers that have not moved it.
    var view: (offset: Double, beside: [Int: ExpandedPage])? {
        switch self {
        case .idle: nil
        case .held(let grip): grip.offset == 0 ? nil : (grip.offset, Self.inView(grip.beside, at: grip.offset))
        case .settling(let settle): (settle.glide.offset, settle.beside)
        }
    }

    /// The only way the gesture changes. `front` is the page the island is on and `pages` are all of
    /// them, in order. Afterwards `page` is the page to be on.
    public mutating func take(_ touch: Touch, front: ExpandedPage, pages: [ExpandedPage], now: Date) {
        switch (self, touch) {
        case (_, .began(let drawn, let pageWidth, let time)):
            var beside: [Int: ExpandedPage] = [:]
            if case .settling(let settle) = self { beside = settle.beside }
            if let index = pages.firstIndex(of: front) {
                // The second page on each side shows when fingers pull the first one past its place.
                for place in [-1, 1, -2, 2] where beside[place] == nil && pages.indices.contains(index + place) {
                    // The order can have changed since the page in view took its place.
                    if !beside.values.contains(pages[index + place]) { beside[place] = pages[index + place] }
                }
            }
            self = .held(Grip(page: front, beside: beside, drawn: self == .idle ? 0 : drawn, pageWidth: max(1, pageWidth), at: time, now: now))
        case (.held(var grip), .moved(let x, let y, let time)):
            grip.move(x: x, y: y, at: time, now: now)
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

    /// Forgets the pages that are gone. Fingers lose their hold when the page they were pulling in is one
    /// of them, but not when it is the page after that.
    mutating func keep(only pages: [ExpandedPage]) {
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

    private mutating func letGo(of grip: Grip, turning place: Int = 0, velocity: Double = 0) {
        guard let page = place == 0 ? grip.page : grip.beside[place] else { return }
        // Places are counted from the page in front, so turning moves all of them.
        var beside: [Int: ExpandedPage] = [:]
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

    private mutating func settle(on page: ExpandedPage, beside: [Int: ExpandedPage], from offset: Double, velocity: Double = 0) {
        self = .settling(Settle(page: page, beside: Self.inView(beside, at: offset), glide: Glide(offset: offset, velocity: velocity)))
    }

    private static func inView(_ beside: [Int: ExpandedPage], at offset: Double) -> [Int: ExpandedPage] {
        beside.filter { abs(Double($0.key) + offset) < 1 }
    }

    // MARK: - Holding

    /// The pages in the fingers' hold.
    public struct Grip: Equatable, Sendable {
        let page: ExpandedPage
        fileprivate(set) var beside: [Int: ExpandedPage]
        fileprivate(set) var heardAt: Date
        /// How far the fingers had pulled the page when they came down: nothing, unless they caught it settling.
        private let start: Double
        private let pageWidth: Double
        /// Where the fingers are, in points from where they came down.
        private var x = 0.0, y = 0.0
        /// Where they were when they had clearly gone sideways. The page follows from there.
        private var origin: Double?
        /// The last `speedWindow` of their movement.
        private var marks: [Mark]

        private struct Mark: Equatable {
            var time: TimeInterval
            var x: Double
        }

        fileprivate init(page: ExpandedPage, beside: [Int: ExpandedPage], drawn: Double, pageWidth: Double, at time: TimeInterval, now: Date) {
            self.page = page
            self.beside = beside
            self.pageWidth = pageWidth
            heardAt = now
            marks = [Mark(time: time, x: 0)]
            start = Self.pull(for: drawn, beside: beside)
        }

        fileprivate var offset: Double { offset(at: x) }

        fileprivate var isSliding: Bool { origin != nil }

        /// Their direction was not sideways, so the gesture is not the pages'.
        fileprivate var wentElsewhere: Bool { origin == nil && hypot(x, y) >= PageSwipe.slack }

        fileprivate mutating func move(x dx: Double, y dy: Double, at time: TimeInterval, now: Date) {
            x += dx
            y += dy
            heardAt = now
            if origin == nil, hypot(x, y) >= PageSwipe.slack, abs(x) > PageSwipe.sideways * abs(y) {
                // The page starts from its place, not `slack` points away from it.
                origin = max(-PageSwipe.slack, min(PageSwipe.slack, x))
            }
            marks.append(Mark(time: time, x: x))
            marks.removeAll { time - $0.time > PageSwipe.speedWindow }
        }

        /// The place of the page to turn to when the fingers lift: -1, 1, or 0 to stay.
        fileprivate func turn(at time: TimeInterval) -> Int {
            // Fingers that went right bring the page before this one.
            let place = x > 0 ? -1 : 1
            guard origin != nil, beside[place] != nil else { return 0 }
            let speed = speed(at: time) { $0 }
            let isFast = abs(speed) >= PageSwipe.flickSpeed
            if isFast, (speed > 0) != (x > 0) { return 0 }
            // A page they caught on its way back can be past the turning point after a short pull.
            let isFlick = isFast && abs(x) >= PageSwipe.flickTravel
            return isFlick || offset * Double(-place) > PageSwipe.turningPoint ? place : 0
        }

        /// How fast the page was moving as the fingers lifted, in pages per second.
        fileprivate func velocity(at time: TimeInterval) -> Double {
            speed(at: time) { offset(at: $0) }
        }

        private func speed(at time: TimeInterval, of position: (Double) -> Double) -> Double {
            guard origin != nil, let first = marks.first, let last = marks.last, last.time > first.time,
                  time - last.time <= PageSwipe.speedWindow else { return 0 }
            return (position(last.x) - position(first.x)) / (last.time - first.time)
        }

        private func offset(at x: Double) -> Double {
            let pull = start + (origin.map { x - $0 } ?? 0) / pageWidth
            let free = Self.free(pull, beside: beside)
            return abs(pull) <= free ? pull : copysign(free + Self.band(abs(pull) - free), pull)
        }

        /// The pull that draws the page at `offset`.
        private static func pull(for offset: Double, beside: [Int: ExpandedPage]) -> Double {
            let free = free(offset, beside: beside)
            return abs(offset) <= free ? offset : copysign(free + unband(abs(offset) - free), offset)
        }

        /// How far the page follows the fingers one to one: until the page beside it is in its place, or
        /// not at all when there is none. After that it follows like a rubber band.
        private static func free(_ pull: Double, beside: [Int: ExpandedPage]) -> Double {
            beside[pull > 0 ? -1 : 1] == nil ? 0 : 1
        }

        /// iOS's rubber band: half speed at first, and never a whole page.
        private static func band(_ pull: Double) -> Double { 1 - 1 / (0.55 * pull + 1) }
        private static func unband(_ offset: Double) -> Double { (1 / (1 - min(offset, 0.9)) - 1) / 0.55 }
    }

    // MARK: - Settling

    public struct Settle: Equatable, Sendable {
        public let page: ExpandedPage
        let beside: [Int: ExpandedPage]
        public let glide: Glide
    }

    /// The way from where the fingers let go to the page's place. It starts at the fingers' speed,
    /// never passes the place, and lands on it standing still.
    ///
    /// It is a cubic, not a spring: a spring strong enough to land this soon pulls hardest at the start,
    /// and threw a page that was dragged slowly ahead at four times the fingers' speed.
    public struct Glide: Equatable, Sendable {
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
}

/// The pages sliding through the open island.
public struct PageSlide: Equatable, Sendable {
    /// A page beside the front one: -1 is its place before it and 1 after it.
    public struct Page: Equatable, Sendable {
        public var page: ExpandedPage
        public var activity: Activity?
        public var place: Int

        public init(page: ExpandedPage, activity: Activity?, place: Int) {
            self.page = page
            self.activity = activity
            self.place = place
        }
    }

    /// How far right of its place the front page is, in pages. The model gives where a glide began, and
    /// `PageSwipe.Glide` says how it goes on.
    public var offset: Double
    public var beside: [Page]
}
