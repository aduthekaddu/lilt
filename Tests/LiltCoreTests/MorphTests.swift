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
                #expect(large.width < open.width / 2 && large.height < open.height / 2, "\(template) \(role)")
            }
        }
    }
}

@Suite("Morph sources")
struct MorphSourceTests {
    private let build = Activity(id: "ext.build", source: "cli", priority: .active,
                                 content: .generic(GenericContent(title: "Build", symbol: "hammer.fill")), startedAt: now)

    private func anchors(_ activity: Activity, _ stage: MorphStage) -> Set<MorphAnchor> {
        Set(MorphRole.travelling(for: activity.content.template).map { MorphAnchor(MorphID(activity: activity.id, role: $0), stage: stage) })
    }

    private var presentations: [Presentation] {
        [.compact(primary: music, secondary: nil), .peek(music), .expanded(page: .activity(music.id), activity: music),
         .hud(HUDState(kind: .volume, level: 0.4)), .expanded(page: .home, activity: nil), .dormant,
         .compact(primary: build, secondary: nil), .expanded(page: .activity(build.id), activity: build)]
    }

    /// Every anchor any of these presentations lays out, as if all were fading in or out at once.
    private var everyAnchor: Set<MorphAnchor> {
        [music, build].reduce(into: Set<MorphAnchor>()) { $0.formUnion(anchors($1, .compact).union(anchors($1, .expanded))) }
    }

    private func sources(_ anchors: Set<MorphAnchor>, on screen: Presentation) -> [MorphID: Int] {
        anchors.filter { $0.isSource(focus: screen.morphFocus) }.reduce(into: [:]) { $0[$1.id, default: 0] += 1 }
    }

    /// One source per element for every pair of presentations, with both sets of anchors laid out.
    @Test func eachElementHasOneSourceAcrossEveryTransition() {
        for from in presentations {
            for to in presentations {
                var laidOut = Set<MorphAnchor>()
                for p in [from, to] {
                    if let subject = p.morphSubject { laidOut.formUnion(anchors(subject.activity, subject.stage)) }
                }
                let counts = sources(laidOut, on: to)
                #expect(counts.values.allSatisfy { $0 == 1 }, "\(from.kind) to \(to.kind)")
                // Everything drawn follows exactly one source.
                for id in to.morphElements(anchors: laidOut) { #expect(counts[id] == 1, "\(from.kind) to \(to.kind): \(id.role)") }
            }
        }
    }

    /// Opening and closing again before the open has finished: all three presentations' anchors
    /// are laid out, and the source moves back with the focus.
    @Test func anInterruptionHandsTheSourceBack() {
        let compact = Presentation.compact(primary: music, secondary: nil)
        let open = Presentation.expanded(page: .activity(music.id), activity: music)
        let laidOut = anchors(music, .compact).union(anchors(music, .expanded))
        let artwork = MorphID(activity: music.id, role: .artwork)
        #expect(sources(laidOut, on: open)[artwork] == 1)
        #expect(MorphAnchor(artwork, stage: .expanded).isSource(focus: open.morphFocus))
        #expect(!MorphAnchor(artwork, stage: .compact).isSource(focus: open.morphFocus))
        #expect(sources(laidOut, on: compact)[artwork] == 1)
        #expect(MorphAnchor(artwork, stage: .compact).isSource(focus: compact.morphFocus))
        #expect(!MorphAnchor(artwork, stage: .expanded).isSource(focus: compact.morphFocus))
        // A peek in the middle keeps the wings' anchors as the source.
        #expect(MorphAnchor(artwork, stage: .compact).isSource(focus: Presentation.peek(music).morphFocus))
    }

    @Test func nothingIsASourceWithoutAFocus() {
        for p in [Presentation.hud(HUDState(kind: .brightness, level: 0.5)), .expanded(page: .home, activity: nil), .dormant, .hidden] {
            #expect(p.morphFocus == nil)
            #expect(sources(everyAnchor, on: p).isEmpty)
        }
        let buildSources = sources(everyAnchor, on: .compact(primary: build, secondary: nil))
        #expect(buildSources == [MorphID(activity: build.id, role: .symbol): 1])
    }
}
