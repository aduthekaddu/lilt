import Foundation
import LiltletKit

/// Why a Liltlet's card cannot go on. Only its own card shows it.
public enum LiltletFailure: Error, Equatable, Sendable {
    case notStarted(String)
    /// Its files are no longer those that the user agreed to.
    case changed
    /// It said nothing for too long, at its start or after a press.
    case silent
    case unreadable(LiltletProblem)
    /// It wrote faster than Lilt reads, for seconds on end.
    case tooMuch
    case crashed(ProcessEnd, lastWords: String?)
    /// It ended as if all were well, and showed nothing.
    case showedNothing

    public var title: String {
        switch self {
        case .notStarted: "Could not start"
        case .changed: "It has changed"
        case .silent: "Not answering"
        case .unreadable: "Sent a card Lilt cannot read"
        case .tooMuch: "Sent too much"
        case .crashed: "Stopped by itself"
        case .showedNothing: "Ended without a card"
        }
    }

    public var detail: String {
        switch self {
        case .notStarted(let reason): reason
        case .changed: "Its files are not those you agreed to."
        case .silent: "Lilt waited and then stopped it."
        case .unreadable(let problem): problem.description
        case .tooMuch: "It wrote without a pause, so Lilt stopped it."
        case .crashed(_, let words?): words
        case .crashed(.exited(127), nil): "A program that it needs is not on this Mac."
        case .crashed(.exited(let status), nil): "It ended with status \(status)."
        // The kernel's signal for a program that has used all the processor time it was given.
        case .crashed(.signaled(24), nil): "It kept the processor busy for too long."
        case .crashed(.signaled(let signal), nil): "It was ended by signal \(signal)."
        case .showedNothing: "It has to write a card before it ends."
        }
    }
}

/// What the island shows of one Liltlet.
public struct LiltletPage: Equatable, Sendable {
    /// Carried by the activities of all of them.
    public static let source = "liltlet"

    public enum Status: Equatable, Sendable {
        case starting, ready
        case failed(LiltletFailure)
    }

    /// What was pressed or sent, until the Liltlet answers.
    public enum Wait: Equatable, Sendable {
        case target(LiltletTarget)
        case input(String)
    }

    public struct Refusal: Equatable, Sendable {
        public var input: String
        public var reason: String
        /// Another one for each refusal, so that the same words shake the field again.
        public var count: Int

        public init(input: String, reason: String, count: Int) { (self.input, self.reason, self.count) = (input, reason, count) }
    }

    public var manifest: LiltletManifest
    /// The last one it sent. It stays, dimmed, when the Liltlet fails.
    public var card: LiltletCard?
    public var status: Status
    public var waiting: Wait?
    public var refusal: Refusal?
    /// How many cards came, for a chart that moves.
    public var cards: Int

    public init(manifest: LiltletManifest, card: LiltletCard? = nil, status: Status = .starting, waiting: Wait? = nil, refusal: Refusal? = nil, cards: Int = 0) {
        (self.manifest, self.card, self.status, self.waiting, self.refusal, self.cards) = (manifest, card, status, waiting, refusal, cards)
    }

    public static func activityID(_ id: String) -> ActivityID { ActivityID("liltlet.\(id)") }

    public var symbol: String { card?.symbol ?? manifest.symbol }
    public var accent: ActivityColor? { (card?.accent ?? manifest.accent).flatMap { ActivityColor(hex: $0) } }
    public var title: String { card?.title ?? manifest.name }
    /// What the closed island shows, while the Liltlet works on.
    public var live: LiltletLive? { if case .failed = status { nil } else { card?.live } }

    /// The buttons, for the keys that go from one to the next. Rows and fields are for the pointer and VoiceOver.
    public var actions: [ActivityAction] {
        guard status == .ready, let card else { return [] }
        return card.body.flatMap { block -> [ActivityAction] in
            guard case .buttons(let buttons) = block.kind else { return [] }
            return buttons.map { ActivityAction(id: Self.actionID($0), title: $0.title, symbol: $0.symbol, role: $0.style == .destructive ? .destructive : .normal) }
        }
    }

    public static func actionID(_ button: LiltletButton) -> String {
        switch button.target {
        case .press(let id): "press:" + id
        case .link(let link): "link:" + link
        case .copy(let text): "copy:" + text
        }
    }

    /// The button that `actions` has under this id.
    public func target(ofAction id: String) -> LiltletTarget? { card?.targets.first { Self.actionID(LiltletButton("", target: $0)) == id } }

    /// How tall the page's body is at the Standard size. Without a card it is as tall as the heading, or as the line that says what went wrong.
    public var height: Double { card.map { LiltletLayout.height(of: $0) } ?? LiltletLayout.heading }
}

/// Every rule about when one Liltlet runs, in the style of `TimerLedger`: events in, effects out. Its program runs while
/// its page is on screen and as long as its card is live, and not at all otherwise.
public struct LiltletLedger: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// Its page came on screen, or left it.
        case shown(Bool)
        case pressed(LiltletTarget)
        case submitted(String, text: String)
        case said(LiltletMessage)
        /// What it wrote cannot be read, or is too much.
        case broke(LiltletFailure)
        case ended(ProcessEnd, lastWords: String?)
        /// The time of `Effect.wake` has come.
        case woke
        case tryAgain
        /// It was turned off, or Lilt quits.
        case stop
    }

    public enum Effect: Equatable, Sendable {
        /// Starts the program, which hears this first.
        case start(LiltletEvent)
        case tell(LiltletEvent)
        /// Tells the program to stop, and makes it when it does not. `ended` follows.
        case end
        /// Asks for `woke` at this time, in place of any time asked for before. Nil for none.
        case wake(Date?)
        case open(String)
        case copy(String)
    }

    enum Phase: Equatable, Sendable {
        case resting
        /// It runs and has not said anything yet.
        case starting
        case running
        /// Its page is closed. It has a moment to keep what it knows.
        case leaving
        /// It was told to stop. What is to happen once it has: nothing, or another start.
        case ending(LiltletEvent?)
    }

    /// How long a Liltlet may take to show its first card, to answer a press, and to tidy up.
    public static let startsWithin = 8.0, answersWithin = 10.0, leavesWithin = 3.0
    /// So many failures in a row, and it starts again only when the user asks.
    static let mostFailures = 3
    /// A press so soon after a control came was meant for what was there before.
    static let newControlAge = 0.3

    public let manifest: LiltletManifest
    private(set) var phase = Phase.resting
    private var card: LiltletCard?
    private var failure: LiltletFailure?
    private var waiting: LiltletPage.Wait?
    private var refusal: LiltletPage.Refusal?
    private var lastInput: String?
    private var isShown = false
    private var cards = 0
    private var failures = 0
    private var startedAt = Date.distantPast
    private var deadline: Date?
    /// The controls of the card before this one, and when this one came.
    private var before: (Set<LiltletTarget>, Date) = ([], .distantPast)

    public init(_ manifest: LiltletManifest) { self.manifest = manifest }

    public static func == (a: Self, b: Self) -> Bool {
        a.page == b.page && a.phase == b.phase && a.isShown == b.isShown && a.failures == b.failures && a.deadline == b.deadline
    }

    public var page: LiltletPage {
        let status: LiltletPage.Status = if let failure { .failed(failure) } else if card == nil { .starting } else { .ready }
        return LiltletPage(manifest: manifest, card: card, status: status, waiting: waiting, refusal: refusal, cards: cards)
    }

    /// Whether its program runs, or is about to end.
    public var isRunning: Bool { phase != .resting }

    public mutating func reduce(_ event: Event, now: Date) -> [Effect] {
        let old = deadline
        var effects = apply(event, now: now)
        if deadline != old { effects.append(.wake(deadline)) }
        return effects
    }

    private mutating func apply(_ event: Event, now: Date) -> [Effect] {
        switch event {
        case .shown(let shown):
            guard shown != isShown else { return [] }
            isShown = shown
            return shown ? come(now) : leave(now)
        case .pressed(let target):
            guard let card, failure == nil, card.targets.contains(target), before.0.contains(target) || now.timeIntervalSince(before.1) >= Self.newControlAge else { return [] }
            switch target {
            case .link(let link): return [.open(link)]
            case .copy(let text): return [.copy(text)]
            case .press(let id): return ask(.press(id), waiting: .target(target), now)
            }
        case .submitted(let id, let text):
            guard let card, failure == nil, card.inputs.contains(id) else { return [] }
            lastInput = id
            return ask(.submit(id, text: text), waiting: .input(id), now)
        case .said(let message): return hear(message, now)
        case .broke(let failure): return phase == .resting ? [] : fail(failure, now)
        case .ended(let end, let words): return ended(end, words, now)
        case .woke:
            guard let deadline, deadline <= now else { return [] }
            self.deadline = nil
            switch phase {
            case .starting: return fail(.silent, now)
            case .running: return waiting == nil ? [] : fail(.silent, now)
            case .leaving:
                phase = .ending(nil)
                return [.end]
            case .resting, .ending: return []
            }
        case .tryAgain:
            (failure, failures) = (nil, 0)
            return isShown ? come(now) : []
        case .stop:
            let runs = isRunning
            self = LiltletLedger(manifest)
            guard runs else { return [] }
            phase = .ending(nil)
            return [.end]
        }
    }

    private mutating func come(_ now: Date) -> [Effect] {
        switch phase {
        case .resting:
            guard failures < Self.mostFailures else { return [] }
            return start(.open, now)
        case .leaving:
            phase = .running
            deadline = nil
            return [.tell(.open)]
        case .running: return [.tell(.open)]
        case .ending:
            if failures < Self.mostFailures { phase = .ending(.open) }
            return []
        case .starting: return []
        }
    }

    private mutating func leave(_ now: Date) -> [Effect] {
        (waiting, refusal) = (nil, nil)
        switch phase {
        case .starting, .running:
            let stays = phase == .running && card?.live != nil
            phase = stays ? .running : .leaving
            deadline = stays ? nil : now + Self.leavesWithin
            return [.tell(.close)]
        case .ending:
            phase = .ending(nil)
            return []
        case .resting, .leaving: return []
        }
    }

    private mutating func start(_ first: LiltletEvent, _ now: Date) -> [Effect] {
        phase = .starting
        failure = nil
        startedAt = now
        deadline = now + Self.startsWithin
        return [.start(first)]
    }

    /// Tells the program what the user did. One that has ended after its last card starts again for it.
    private mutating func ask(_ event: LiltletEvent, waiting wait: LiltletPage.Wait, _ now: Date) -> [Effect] {
        guard waiting == nil else { return [] }
        let effects: [Effect]
        switch phase {
        case .starting, .running: effects = [.tell(event)]
        case .resting: effects = start(event, now)
        case .leaving, .ending: return []
        }
        (waiting, refusal) = (wait, nil)
        deadline = now + Self.answersWithin
        return effects
    }

    private mutating func hear(_ message: LiltletMessage, _ now: Date) -> [Effect] {
        switch phase {
        case .resting, .ending: return []
        case .starting, .running, .leaving: break
        }
        if now.timeIntervalSince(startedAt) > Self.answersWithin { failures = 0 }
        waiting = nil
        switch message {
        case .refuse(let reason):
            if let lastInput { refusal = LiltletPage.Refusal(input: lastInput, reason: reason, count: (refusal?.count ?? 0) + 1) }
        case .card(let new):
            if new.targets != card?.targets { before = (card?.targets ?? [], now) }
            card = new
            refusal = nil
            cards += 1
        }
        if isShown {
            phase = .running
            deadline = nil
        } else if card?.live != nil {
            phase = .running
            deadline = nil
        } else if phase != .leaving {
            // What it did after its page closed is done.
            phase = .leaving
            deadline = now + Self.leavesWithin
        }
        return []
    }

    private mutating func fail(_ failure: LiltletFailure, _ now: Date) -> [Effect] {
        note(failure)
        if case .ending = phase { return [] }
        phase = .ending(nil)
        return [.end]
    }

    private mutating func note(_ failure: LiltletFailure) {
        self.failure = failure
        failures += 1
        (waiting, refusal, deadline) = (nil, nil, nil)
        card?.live = nil
    }

    private mutating func ended(_ end: ProcessEnd, _ words: String?, _ now: Date) -> [Effect] {
        let old = phase
        phase = .resting
        deadline = nil
        switch old {
        case .resting: return []
        case .ending(let next):
            guard let next, isShown else { return [] }
            return start(next, now)
        case .leaving:
            card?.live = nil
            return []
        case .starting, .running:
            card?.live = nil
            guard end == .exited(0) else {
                note(.crashed(end, lastWords: words))
                return []
            }
            if card == nil { note(.showedNothing) }
            waiting = nil
            return []
        }
    }
}
