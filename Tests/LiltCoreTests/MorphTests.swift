import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)

private let music = Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                             content: .nowPlaying(NowPlayingContent(title: "t", artist: "a", isPlaying: true, elapsedAnchor: now)), startedAt: now)
private let timer = Activity(id: "timer.1", source: "timer", priority: .active,
                             content: .timer(TimerContent(label: "Tea", duration: 60, endsAt: now)), startedAt: now)

@Suite("Morph")
struct MorphTests {
    private func anchors(_ activity: Activity, _ stage: MorphStage) -> Set<MorphAnchor> {
        Set(MorphRole.travelling(for: activity.content.template).map { MorphAnchor(MorphID(activity: activity.id, role: $0), stage: stage) })
    }

    @Test func elementsAreDrawnOnlyWhereTheCurrentPresentationHasAnAnchor() {
        let compact = Presentation.compact(primary: music, secondary: nil)
        #expect(compact.morphElements(anchors: []).isEmpty)
        #expect(compact.morphElements(anchors: anchors(music, .compact)).map { $0.role } == [MorphRole.artwork, .bars])
        // Anchors left by the open island on its way out do not count for the wings.
        #expect(compact.morphElements(anchors: anchors(music, .expanded)).isEmpty)
        // Nor do another activity's.
        #expect(compact.morphElements(anchors: anchors(timer, .compact)).isEmpty)
    }

    private func generic(_ id: ActivityID) -> Activity {
        Activity(id: id, source: "cli", priority: .active,
                 content: .generic(GenericContent(title: id.rawValue, symbol: "hammer.fill")), startedAt: now)
    }

    /// Two activities of the same kind share every role, so only the activity id keeps them apart.
    @Test func sameKindActivitiesNeverMatchEachOther() {
        let build = generic("ext.build")
        let deploy = generic("ext.deploy")
        #expect(MorphID(activity: build.id, role: .symbol) != MorphID(activity: deploy.id, role: .symbol))
        // `build` is leaving the wings while `deploy` arrives: both sets of anchors are laid out.
        let outgoing = anchors(build, .compact).union(anchors(build, .expanded))
        let incoming = Presentation.compact(primary: deploy, secondary: nil)
        #expect(incoming.morphElements(anchors: outgoing).isEmpty)
        let both = outgoing.union(anchors(deploy, .compact))
        #expect(incoming.morphElements(anchors: both) == [MorphID(activity: deploy.id, role: .symbol)])
        #expect(Presentation.compact(primary: build, secondary: nil).morphElements(anchors: both)
            == [MorphID(activity: build.id, role: .symbol)])
    }

    @Test func aNewPlayerDoesNotMatchTheOldOne() {
        let other = Activity(id: "nowplaying.2", source: "nowplaying", priority: .active, content: music.content, startedAt: now)
        let both = anchors(music, .compact).union(anchors(other, .expanded))
        let open = Presentation.expanded(page: .activity(other.id), activity: other)
        #expect(open.morphElements(anchors: anchors(music, .compact).union(anchors(music, .expanded))).isEmpty)
        #expect(open.morphElements(anchors: both).allSatisfy { $0.activity == other.id })
        #expect(open.morphElements(anchors: both).count == 2)
    }

    @Test func aPeekKeepsTheWingsAsTheyAre() {        #expect(Presentation.peek(music).morphSubject?.stage == .compact)
        #expect(Presentation.peek(music).morphElements(anchors: anchors(music, .compact)).count == 2)
    }

    @Test func nothingIsSharedWithAHUDOrTheHomePage() {
        let all = anchors(music, .compact).union(anchors(music, .expanded))
        #expect(Presentation.hud(HUDState(kind: .volume, level: 0.5)).morphElements(anchors: all).isEmpty)
        #expect(Presentation.expanded(page: .home, activity: nil).morphElements(anchors: all).isEmpty)
        #expect(Presentation.expanded(page: .activity(music.id), activity: music).morphElements(anchors: all).count == 2)
    }

    /// The bug this guards against: a shared element drawn at the size of the whole island.
    @Test func everySharedElementIsSmallerThanTheIslandAroundIt() {
        let layout = IslandLayout(notch: notch)
        for template in ActivityContent.Template.allCases {
            let compactHeight = layout.geometry(for: .dormant).height
            let open = IslandLayout.expandedSize(for: template, notch: notch)
            for role in MorphRole.travelling(for: template) {
                let small = MorphMetrics.size(role, template: template, stage: .compact)
                let large = MorphMetrics.size(role, template: template, stage: .expanded)
                #expect(small.width > 0 && small.height > 0 && small.height <= compactHeight, "\(template) \(role)")
                #expect(small.width <= IslandLayout.wing(for: template), "\(template) \(role)")
                #expect(large.width >= small.width && large.height >= small.height, "\(template) \(role)")
                #expect(large.width < open.width / 2, "\(template) \(role)")
                // The picture a transform works on is as tall as its page's body, beside the words.
                let tallest = role == .picture ? open.height - notch.height : open.height / 2
                #expect(large.height < tallest, "\(template) \(role)")
            }
        }
    }

    /// The notch sets how tall the wings are, so what they show does not change with the open size.
    @Test(arguments: OpenSize.allCases)
    func aSharedElementScalesInTheOpenIslandOnly(openSize: OpenSize) {
        for template in ActivityContent.Template.allCases {
            for role in MorphRole.travelling(for: template) {
                let standard = MorphStage.allCases.map { MorphMetrics.size(role, template: template, stage: $0) }
                for (stage, before) in zip(MorphStage.allCases, standard) {
                    let size = MorphMetrics.size(role, template: template, stage: stage, openSize: openSize)
                    let factor = stage == .expanded ? openSize.factor : 1
                    #expect(size.width == before.width * factor && size.height == before.height * factor, "\(template) \(role) \(stage)")
                }
            }
        }
    }
}

/// One step of a timeline: the model reaches `presentation` at `time`; SwiftUI either renders it,
/// or skips it because a later change arrived before the next frame.
private struct MorphStep {
    let time: Double
    let presentation: Presentation
    var rendered = true
}

/// Plays a timeline of presentations the way the island renders it. Only rendered presentations
/// lay out anchors and update the sources (the content view does both in the same update). The
/// outgoing presentation's anchors stay laid out, and the shared elements `MorphLayer` stops
/// drawing stay on screen, until their removal (the content fade's exit) completes; a view that
/// comes back before then is the same view again.
private struct MorphTimeline {
    let removal = MotionSystem().contentFade.exit
    var sources = MorphSources()
    /// What the model holds, rendered or not.
    var model: Presentation = .dormant
    /// What SwiftUI last rendered.
    var screen: Presentation = .dormant
    /// Anchors laid out by rendered presentations fading out, and when they left.
    var leaving: [MorphAnchor: Date] = [:]
    /// Elements `MorphLayer` draws for the presentation on screen.
    var drawn: Set<MorphID> = []
    /// Elements in their removal transition, and when it began.
    var removing: [MorphID: Date] = [:]
    /// Every element checked, and how often, so a test can tell the checks were not vacuous.
    var checked: [MorphID: Int] = [:]
    var skips = 0

    mutating func reach(_ step: MorphStep, at time: Date) {
        model = step.presentation
        if step.rendered { render(at: time) } else { skips += 1 }
    }

    /// SwiftUI renders whatever the model holds now.
    mutating func render(at time: Date) {
        let next = model
        prune(at: time)
        for anchor in screen.morphAnchors where !next.morphAnchors.contains(anchor) { leaving[anchor] = leaving[anchor] ?? time }
        for anchor in next.morphAnchors { leaving[anchor] = nil }
        sources.rendered(next, at: time, removal: removal)
        screen = next
        let nextDrawn = Set(next.morphElements(anchors: mounted))
        for id in drawn.subtracting(nextDrawn) { removing[id] = removing[id] ?? time }
        for id in nextDrawn { removing[id] = nil }
        drawn = nextDrawn
        check(at: time, "rendering \(next.kind)")
    }

    /// The anchors actually laid out: the rendered presentation's and those still fading out.
    var mounted: Set<MorphAnchor> { screen.morphAnchors.union(leaving.keys) }

    mutating func prune(at time: Date) {
        leaving = leaving.filter { time.timeIntervalSince($0.value) < removal }
        removing = removing.filter { time.timeIntervalSince($0.value) < removal }
    }

    /// Every drawn element, and every element still fading out, has exactly one source, and that
    /// source is an anchor that is mounted. No element has two.
    mutating func check(at time: Date, _ label: String) {
        prune(at: time)
        var counts: [MorphID: Int] = [:]
        for anchor in mounted where sources.isSource(anchor) { counts[anchor.id, default: 0] += 1 }
        #expect(counts.values.allSatisfy { $0 == 1 }, "\(label): two sources")
        for id in drawn.union(removing.keys) {
            #expect(counts[id] == 1, "\(label): \(id.activity).\(id.role) has \(counts[id] ?? 0) mounted sources")
            checked[id, default: 0] += 1
        }
    }

    /// Plays the steps, checking every 5 ms in between and until all has settled.
    static func play(_ steps: [MorphStep]) -> MorphTimeline {
        var timeline = MorphTimeline()
        var pending = steps
        let end = (steps.map(\.time).max() ?? 0) + 0.5
        for i in 0...Int(end / 0.005) {
            let t = Double(i) * 0.005
            let time = now.addingTimeInterval(t)
            while let first = pending.first, first.time <= t + 1e-9 {
                pending.removeFirst()
                timeline.reach(first, at: time)
            }
            timeline.check(at: time, "at \(t)")
        }
        return timeline
    }

    static func play(_ steps: [(Double, Presentation)]) -> MorphTimeline {
        play(steps.map { MorphStep(time: $0.0, presentation: $0.1) })
    }
}

/// A small deterministic generator, so random timelines are the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

@Suite("Morph sources")
struct MorphSourceTests {
    private let build = Activity(id: "ext.build", source: "cli", priority: .active,
                                 content: .generic(GenericContent(title: "Build", symbol: "hammer.fill")), startedAt: now)
    private let deploy = Activity(id: "ext.deploy", source: "cli", priority: .active,
                                  content: .generic(GenericContent(title: "Deploy", symbol: "shippingbox.fill")), startedAt: now)
    private var hud: Presentation { .hud(HUDState(kind: .volume, level: 0.4)) }
    private var compact: Presentation { .compact(primary: music, secondary: nil) }
    private var open: Presentation { .expanded(page: .activity(music.id), activity: music) }
    private let home = Presentation.expanded(page: .home, activity: nil)
    private let artwork = MorphID(activity: music.id, role: .artwork)

    private var presentations: [Presentation] {
        [compact, .peek(music), open, hud, home, .dormant,
         .compact(primary: timer, secondary: nil), .expanded(page: .activity(timer.id), activity: timer),
         .compact(primary: build, secondary: nil), .compact(primary: deploy, secondary: nil),
         .expanded(page: .activity(build.id), activity: build)]
    }

    // The case from review: the wings' artwork and bars fade out under the HUD and must keep
    // following the wings' anchors until they are gone.
    @Test func elementsLeavingForAHUDKeepTheirSource() {
        var timeline = MorphTimeline.play([(0, compact), (0.1, hud)])
        #expect(timeline.checked[artwork, default: 0] > 30)
        // Mid-removal, the outgoing compact anchor is still the artwork's source.
        timeline = MorphTimeline.play([(0, compact), (0.1, hud), (0.15, hud)])
        #expect(timeline.sources.isSource(MorphAnchor(artwork, stage: .compact)))
        var sources = MorphSources()
        sources.rendered(compact, at: now, removal: 0.12)
        sources.rendered(hud, at: now.addingTimeInterval(0.1), removal: 0.12)
        #expect(sources.isSource(MorphAnchor(artwork, stage: .compact)))
        #expect(!sources.isSource(MorphAnchor(artwork, stage: .expanded)))
    }

    @Test func oneActivityGivingWayToAnother() {
        let toTimer = MorphTimeline.play([(0, compact), (0.1, .compact(primary: timer, secondary: nil))])
        #expect(toTimer.checked[artwork, default: 0] > 0 && toTimer.checked[MorphID(activity: timer.id, role: .ring), default: 0] > 0)
        // Same kind: both activities have a symbol, kept apart by their ids.
        let toDeploy = MorphTimeline.play([(0, .compact(primary: build, secondary: nil)), (0.1, .compact(primary: deploy, secondary: nil))])
        #expect(toDeploy.checked[MorphID(activity: build.id, role: .symbol), default: 0] > 0)
        #expect(toDeploy.checked[MorphID(activity: deploy.id, role: .symbol), default: 0] > 0)
    }

    @Test func aPageGivingWayToHome() {
        let timeline = MorphTimeline.play([(0, open), (0.1, home)])
        #expect(timeline.checked[artwork, default: 0] > 0)
        var sources = MorphSources()
        sources.rendered(open, at: now, removal: 0.12)
        sources.rendered(home, at: now.addingTimeInterval(0.1), removal: 0.12)
        #expect(sources.isSource(MorphAnchor(artwork, stage: .expanded)))
    }

    /// Opening, closing before the open finishes, and reversing again, then away to a HUD and back.
    @Test func interruptionsHandTheSourceBackAndForth() {
        let timeline = MorphTimeline.play([(0, compact), (0.05, open), (0.1, compact), (0.15, open), (0.2, hud), (0.25, compact), (0.3, .peek(music)), (0.33, open)])
        #expect(timeline.checked[artwork, default: 0] > 50)
        var sources = MorphSources()
        sources.rendered(compact, at: now, removal: 0.12)
        sources.rendered(open, at: now.addingTimeInterval(0.05), removal: 0.12)
        #expect(sources.isSource(MorphAnchor(artwork, stage: .expanded)) && !sources.isSource(MorphAnchor(artwork, stage: .compact)))
        sources.rendered(compact, at: now.addingTimeInterval(0.1), removal: 0.12)
        #expect(sources.isSource(MorphAnchor(artwork, stage: .compact)) && !sources.isSource(MorphAnchor(artwork, stage: .expanded)))
    }

    /// Every pair of presentations, and every pair reversed halfway through.
    @Test func everyTransitionKeepsOneSourcePerDrawnElement() {
        for from in presentations {
            for to in presentations {
                _ = MorphTimeline.play([(0, from), (0.1, to)])
                _ = MorphTimeline.play([(0, from), (0.1, to), (0.16, from)])
            }
        }
    }

    @Test func rapidChainsKeepOneSourcePerDrawnElement() {
        let chain = presentations + presentations.reversed()
        let timeline = MorphTimeline.play(chain.enumerated().map { (Double($0.offset) * 0.03, $0.element) })
        #expect(timeline.checked.count >= 5)
    }

    // The case from the sixth review: the island closes and a HUD arrives before SwiftUI renders
    // the closed island. Compact never mounts, so the expanded anchors must stay the sources of
    // the artwork and bars fading out under the HUD.
    @Test func aSkippedPresentationNeverBecomesASource() {
        let timeline = MorphTimeline.play([
            MorphStep(time: 0, presentation: open),
            MorphStep(time: 0.3, presentation: compact, rendered: false),
            MorphStep(time: 0.3, presentation: hud),
        ])
        #expect(timeline.skips == 1)
        #expect(timeline.checked[artwork, default: 0] > 20)
        var sources = MorphSources()
        sources.rendered(open, at: now, removal: 0.12)
        sources.rendered(hud, at: now.addingTimeInterval(0.3), removal: 0.12)
        #expect(sources.isSource(MorphAnchor(artwork, stage: .expanded)))
        #expect(!sources.isSource(MorphAnchor(artwork, stage: .compact)))
    }

    /// Skips in the middle of interruptions: the model opens, closes and opens again within a
    /// frame, or peeks and closes between frames.
    @Test func skipsDuringInterruptions() {
        let steps = [
            MorphStep(time: 0, presentation: compact),
            MorphStep(time: 0.05, presentation: open),
            MorphStep(time: 0.08, presentation: compact, rendered: false),
            MorphStep(time: 0.08, presentation: open),
            MorphStep(time: 0.12, presentation: hud, rendered: false),
            MorphStep(time: 0.12, presentation: compact),
            MorphStep(time: 0.15, presentation: .peek(music), rendered: false),
            MorphStep(time: 0.15, presentation: home),
            MorphStep(time: 0.2, presentation: open, rendered: false),
            MorphStep(time: 0.2, presentation: .compact(primary: build, secondary: nil)),
        ]
        let timeline = MorphTimeline.play(steps)
        #expect(timeline.skips == 4)
        #expect(timeline.checked[artwork, default: 0] > 20)
        #expect(timeline.checked[MorphID(activity: build.id, role: .symbol), default: 0] > 20)
    }

    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
    func randomTimelinesWithSkips(seed: UInt64) {
        var random = SeededGenerator(state: seed)
        var steps: [MorphStep] = []
        var time = 0.0
        for _ in 0..<60 {
            // Some changes land in the same frame as the next one and are never rendered.
            let skipped = Int.random(in: 0..<4, using: &random) == 0
            steps.append(MorphStep(time: time, presentation: presentations.randomElement(using: &random)!, rendered: !skipped))
            if !skipped { time += Double.random(in: 0.005...0.2, using: &random) }
        }
        steps[steps.count - 1].rendered = true
        let timeline = MorphTimeline.play(steps)
        #expect(timeline.skips > 5)
        #expect(timeline.checked.values.reduce(0, +) > 100)
    }

    @Test func forgottenOnceTheirRemovalHasFinished() {
        var sources = MorphSources()
        sources.rendered(compact, at: now, removal: 0.12)
        sources.rendered(hud, at: now.addingTimeInterval(0.1), removal: 0.12)
        sources.rendered(home, at: now.addingTimeInterval(0.2), removal: 0.12)
        #expect(sources.isSource(MorphAnchor(artwork, stage: .compact)))
        sources.rendered(hud, at: now.addingTimeInterval(0.22), removal: 0.12)
        #expect(!sources.isSource(MorphAnchor(artwork, stage: .compact)))
        #expect(sources.entries.isEmpty)
    }
}
