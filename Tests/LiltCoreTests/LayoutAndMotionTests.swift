import Foundation
import Testing
@testable import LiltCore

private let notch = NotchMetrics(width: 179, height: 32, hasNotch: true)
private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func playing(_ title: String, elapsed: Double) -> Activity {
    Activity(id: "music", source: "nowplaying", priority: .active,
             content: .nowPlaying(NowPlayingContent(title: title, artist: "A", isPlaying: true, duration: 200,
                                                    elapsed: elapsed, elapsedAnchor: now)),
             startedAt: now)
}

@Suite("Layout")
struct LayoutTests {
    let layout = IslandLayout(notch: notch)

    @Test func dormantSitsExactlyUnderTheNotch() {
        let g = layout.geometry(for: .dormant)
        #expect(g.width == 179 && g.height == 32 && g.topRadius == 0 && g.opacity == 1)
    }

    @Test func updatesWithinATemplateNeverResize() {
        let a = layout.geometry(for: .compact(primary: playing("Short", elapsed: 1), secondary: nil))
        let b = layout.geometry(for: .compact(primary: playing("A much, much longer title that scrolls", elapsed: 90), secondary: nil))
        #expect(a == b)
    }

    @Test func sizesGrowWithPresentationRank() {
        let dormant = layout.geometry(for: .dormant)
        let compact = layout.geometry(for: .compact(primary: playing("x", elapsed: 0), secondary: nil))
        let peek = layout.geometry(for: .peek(playing("x", elapsed: 0)))
        let expanded = layout.geometry(for: .expanded(page: .activity("music"), activity: playing("x", elapsed: 0)))
        #expect(dormant.width < compact.width && compact.width < peek.width)
        #expect(compact.height < peek.height && peek.height < expanded.height)
        #expect(expanded.shadow == 1 && dormant.shadow == 0)
    }

    @Test func breathingIsSmallAndOnlyGrows() {
        let rest = layout.geometry(for: .dormant)
        let hover = layout.geometry(for: .dormant, hover: .inside)
        #expect(hover.width > rest.width && hover.width - rest.width <= 16)
        #expect(hover.height > rest.height && hover.height - rest.height <= 4)
    }

    @Test func canvasHoldsEveryShapeWithOvershootRoom() {
        let canvas = layout.canvasSize
        let shapes: [Presentation] = [
            .dormant, .hud(HUDState(kind: .volume, level: 1)), .peek(playing("x", elapsed: 0)),
            .expanded(page: .home, activity: nil),
            .expanded(page: .activity("music"), activity: playing("x", elapsed: 0)),
        ]
        for presentation in shapes {
            let g = layout.geometry(for: presentation, hover: .inside)
            let overshoot = 1 + MotionSystem(preset: .lively).spring(.open).overshoot
            #expect(g.width * overshoot + 40 <= canvas.width)
            #expect(g.height * overshoot + 30 <= canvas.height)
        }
    }

    @Test func hiddenKeepsTheShapeButFadesOut() {
        #expect(layout.geometry(for: .hidden).opacity == 0)
    }

    @Test func displaysWithoutANotchGetASliver() {
        let g = IslandLayout(notch: .simulated(menuBarHeight: 24)).geometry(for: .dormant)
        #expect(g.height <= 8 && g.width < 170)
    }
}

@Suite("Motion")
struct MotionTests {
    @Test func stepResponseStartsAtRestAndArrives() {
        for token in MotionToken.allCases {
            let spring = MotionSystem.base(token)
            #expect(spring.value(at: 0) == 0)
            #expect(abs(spring.value(at: 3) - 1) < 0.001)
        }
    }

    /// Gentle's close is damped past critical. A clock read long after a change still finds it arrived.
    @Test func aSpringStaysArrivedHoweverLate() {
        for preset in MotionPreset.all {
            for token in MotionToken.allCases {
                let spring = MotionSystem(preset: preset).spring(token)
                for late in [10.0, 180, 600, 86_400] {
                    #expect(abs(spring.value(at: late) - 1) < 1e-9, "\(preset.name) \(token) after \(late) s")
                }
            }
        }
    }

    @Test func analyticOvershootMatchesTheCurve() {
        let spring = SpringSpec(response: 0.4, dampingRatio: 0.74)
        let peak = stride(from: 0.0, to: 1.5, by: 0.0005).map { spring.value(at: $0) }.max()! - 1
        #expect(abs(peak - spring.overshoot) < 0.002)
    }

    @Test func balancedTargets() {
        let motion = MotionSystem()
        let open = motion.spring(.open)
        #expect((0.02...0.05).contains(open.overshoot))
        #expect(open.settlingTime() < 0.40)
        let close = motion.spring(.close)
        #expect(close.overshoot < 0.001)
        #expect(close.settlingTime() < 0.36)
        #expect(motion.spring(.content).overshoot == 0)
    }

    @Test func presetsOrderByLiveliness() {
        let gentle = MotionSystem(preset: .gentle).spring(.open)
        let balanced = MotionSystem(preset: .balanced).spring(.open)
        let snappy = MotionSystem(preset: .snappy).spring(.open)
        let lively = MotionSystem(preset: .lively).spring(.open)
        let playful = MotionSystem(preset: .playful).spring(.open)
        #expect(gentle.overshoot < balanced.overshoot && balanced.overshoot < lively.overshoot)
        #expect(lively.overshoot < playful.overshoot && playful.overshoot < 0.10)
        #expect(snappy.settlingTime() < balanced.settlingTime())
    }

    @Test func fastSettlingTimeMatchesBruteForceScan() {
        func bruteForce(_ spring: SpringSpec, offset: Double, velocity: Double, within: Double, step: Double) -> Double {
            var lastOutside = 0.0
            var t = 0.0
            while t < 6 {
                if abs(spring.released(offset: offset, velocity: velocity, after: t).offset) > within { lastOutside = t }
                t += step
            }
            return lastOutside + step
        }
        for preset in MotionPreset.all {
            for token in MotionToken.allCases {
                let spring = MotionSystem(preset: preset).spring(token)
                let fast = spring.settlingTime()
                let ref = bruteForce(spring, offset: -1, velocity: 0, within: 0.02, step: 0.0005)
                #expect(abs(fast - ref) <= 0.001, "\(preset.name) \(token): fast=\(fast) ref=\(ref)")
            }
        }
        // Underdamped, critically damped, and overdamped with initial velocity.
        for spring in [SpringSpec(response: 0.36, dampingRatio: 0.6), SpringSpec(response: 0.45, dampingRatio: 1.0), SpringSpec(response: 0.4, dampingRatio: 1.15)] {
            for (offset, velocity) in [(-1.0, 0.0), (0.6, -4.5), (-0.3, 8.0), (0.005, 0.0)] {
                let fast = spring.settlingTime(offset: offset, velocity: velocity, within: 0.01)
                let ref = bruteForce(spring, offset: offset, velocity: velocity, within: 0.01, step: 0.001)
                #expect(abs(fast - ref) <= 0.002, "z=\(spring.dampingRatio) x0=\(offset) v0=\(velocity): fast=\(fast) ref=\(ref)")
            }
        }
    }

    @Test func closingNeverWobblesInAnyPreset() {
        for preset in MotionPreset.all {
            #expect(MotionSystem(preset: preset).spring(.close).overshoot < 0.005)
        }
    }

    @Test func reduceMotionRemovesBounce() {
        let motion = MotionSystem(preset: .lively, reduceMotion: true)
        for token in MotionToken.allCases {
            #expect(motion.spring(token).overshoot == 0)
            #expect(motion.spring(token).response <= 0.25)
        }
    }

    @Test func transitionsPickTheRightSpring() {
        #expect(MotionSystem.token(from: .dormant, to: .expanded) == .open)
        #expect(MotionSystem.token(from: .expanded, to: .compact) == .close)
        #expect(MotionSystem.token(from: .compact, to: .compact) == .shift)
        #expect(MotionSystem.token(from: .compact, to: .hud) == .hud)
        #expect(MotionSystem.token(from: .hud, to: .dormant) == .hud)
    }

    /// Content without a counterpart must be well on its way in before the silhouette is 40 %
    /// of the way to its new shape, and must leave quickly and only lightly blurred.
    @Test func contentFadesKeepPaceWithTheSilhouette() {
        for preset in MotionPreset.all {
            let motion = MotionSystem(preset: preset)
            let fade = motion.contentFade
            #expect(fade.blur <= 3)
            #expect(fade.exit <= 0.12)
            #expect(fade.enter.overshoot == 0)
            for token in [MotionToken.open, .close, .shift, .hud] {
                let silhouette = motion.spring(token)
                let fortyPercent = stride(from: 0.0, to: 1, by: 0.001).first { silhouette.value(at: $0) >= 0.4 }!
                #expect(fade.enter.value(at: fortyPercent) > 0.25, "\(preset.name) \(token)")
            }
        }
    }

    @Test func reduceMotionFadesWithoutBlur() {
        #expect(MotionSystem(reduceMotion: true).contentFade.blur == 0)
        #expect(MotionSystem(reduceMotion: true).textReplace.blur == 0)
    }

    /// Words replaced in place (a drive's "Ejecting…" becoming "Ejected"): the old text is mostly
    /// gone before the new one is half in, the two are never both clearly visible, and the change
    /// is over well before the quarter second the spring's cross-fade used to take.
    @Test func replacedTextLeavesBeforeTheNewTextArrives() {
        for reduceMotion in [false, true] {
            let replace = MotionSystem(reduceMotion: reduceMotion).textReplace
            let samples = stride(from: 0.0, through: replace.duration, by: 0.001)
            for t in samples where replace.incomingOpacity(at: t) >= 0.5 {
                #expect(replace.outgoingOpacity(at: t) <= 0.1, "t = \(t)")
            }
            let overlap = samples.map { min(replace.outgoingOpacity(at: $0), replace.incomingOpacity(at: $0)) }.max() ?? 1
            #expect(overlap < 0.2)
            #expect(replace.outgoingOpacity(at: replace.exit) == 0)
            #expect(replace.incomingOpacity(at: replace.duration) == 1)
            #expect(replace.duration <= 0.2)
            #expect(replace.blur <= 2)
        }
    }

    /// One open page replacing another (Now Playing to Home, Home to a new timer): the old page
    /// leaves faster than the new one arrives and starts going first, at most a faint trace of it
    /// shows under the new one, and it is gone before the new page is half in. The same with every
    /// preset; Reduce Motion keeps the timing and drops the blur.
    @Test func aNewPageArrivesAfterTheOldOneHasLeft() {
        let reference = MotionSystem().pageSwap
        for preset in MotionPreset.all {
            for reduceMotion in [false, true] {
                let swap = MotionSystem(preset: preset, reduceMotion: reduceMotion).pageSwap
                #expect(swap.blur == (reduceMotion ? 0 : 2))
                #expect(swap.exit == reference.exit && swap.enterDelay == reference.enterDelay && swap.enter == reference.enter)
            }
        }
        let swap = reference
        #expect(swap.exit < swap.enter)
        #expect(swap.enterDelay > 0 && swap.enterDelay < swap.exit)
        let samples = stride(from: 0.0, through: swap.duration, by: 0.001)
        for t in samples where swap.incomingOpacity(at: t) >= 0.5 {
            #expect(swap.outgoingOpacity(at: t) == 0, "t = \(t)")
        }
        let trace = samples.map { min(swap.outgoingOpacity(at: $0), swap.incomingOpacity(at: $0)) }.max() ?? 1
        #expect(trace < 0.15)
        #expect(swap.incomingOpacity(at: swap.enterDelay) == 0)
        #expect(swap.incomingOpacity(at: swap.duration) == 1)
        #expect(swap.duration <= 0.3)
    }

    /// A line that changed within about a quarter second of its last change shows the new words
    /// at once; one that changes after a pause, or for the first time, swaps.
    @Test func changesInQuickSuccessionShowAtOnce() {
        #expect(!ContentSwap.showsAtOnce(sinceLastChange: nil))
        for since in [0.0, 0.01, 0.05, 0.1, 0.2, 0.24] {
            #expect(ContentSwap.showsAtOnce(sinceLastChange: since), "\(since) s")
        }
        for since in [0.25, 0.3, 1, 60] {
            #expect(!ContentSwap.showsAtOnce(sinceLastChange: since), "\(since) s")
        }
        // The clock went back: no trust in the interval, so it counts as a pause.
        #expect(!ContentSwap.showsAtOnce(sinceLastChange: -0.05))
        // The window covers a whole swap, so a change while one is running always shows at once.
        #expect(ContentSwap.streamWindow > MotionSystem().textReplace.duration)
    }

    /// A script updating every 50 ms ("Linking 34%", "Linking 35%"…): the first change swaps, the
    /// next cuts that swap short, and the rest change in place, so the text is fully drawn from
    /// the second update on. A change after a pause swaps again.
    @Test func aStreamOfUpdatesStaysReadable() {
        let timing = MotionSystem().textReplace
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var changes = TextChanges()
        #expect(changes.changed(at: start, timing: timing) == .swap)
        #expect(changes.generation == 1 && !changes.arrivesAtOnce)
        #expect(changes.changed(at: start.addingTimeInterval(0.05), timing: timing) == .cut)
        #expect(changes.generation == 2 && changes.arrivesAtOnce)
        for step in 2...60 {
            #expect(changes.changed(at: start.addingTimeInterval(Double(step) * 0.05), timing: timing) == .inPlace)
        }
        #expect(changes.generation == 2)
        // Three seconds later, after the stream has stopped.
        #expect(changes.changed(at: start.addingTimeInterval(6), timing: timing) == .swap)
        #expect(changes.generation == 3 && !changes.arrivesAtOnce)
        // Quick again, but after this swap has finished: nothing to cut, so in place.
        #expect(changes.changed(at: start.addingTimeInterval(6.22), timing: timing) == .inPlace)
        #expect(changes.generation == 3)
    }

    /// Changes spaced just over the window apart each get the full swap.
    @Test func changesAfterAPauseEachSwap() {
        let timing = MotionSystem().textReplace
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var changes = TextChanges()
        for step in 0..<5 {
            #expect(changes.changed(at: start.addingTimeInterval(Double(step) * 0.3), timing: timing) == .swap)
        }
        #expect(changes.generation == 5)
        // The clock jumping back counts as a pause.
        #expect(changes.changed(at: start, timing: timing) == .swap)
    }

    /// Only a change of page in an island that stays open swaps page bodies.
    @Test func onlyAPageChangeInAnOpenIslandSwapsPages() {
        let timer = Activity(id: "timer.1", source: "timer", priority: .active,
                             content: .timer(TimerContent(label: "5 min", duration: 300, endsAt: Date(timeIntervalSinceReferenceDate: 300))),
                             startedAt: Date(timeIntervalSinceReferenceDate: 0))
        var paused = timer
        if case .timer(var content) = paused.content {
            content.phase = .paused(remaining: 120)
            paused.content = .timer(content)
        }
        let home = Presentation.expanded(page: .home, activity: nil)
        let timerPage = Presentation.expanded(page: .activity("timer.1"), activity: timer)
        #expect(Presentation.swapsPage(from: home, to: timerPage))
        #expect(Presentation.swapsPage(from: timerPage, to: home))
        #expect(Presentation.swapsPage(from: home, to: .expanded(page: .dropZone, activity: nil)))
        // The timer updating on its own page.
        #expect(!Presentation.swapsPage(from: timerPage, to: .expanded(page: .activity("timer.1"), activity: paused)))
        // Opening and closing.
        #expect(!Presentation.swapsPage(from: .compact(primary: timer, secondary: nil), to: timerPage))
        #expect(!Presentation.swapsPage(from: .dormant, to: home))
        #expect(!Presentation.swapsPage(from: timerPage, to: .compact(primary: timer, secondary: nil)))
        #expect(!Presentation.swapsPage(from: nil, to: home))
    }

    @Test func aCoverTurnsOverInAboutHalfASecondWithoutRocking() {
        for preset in MotionPreset.all {
            let flip = MotionSystem(preset: preset).spring(.flip)
            #expect(flip.overshoot == 0)
            #expect((0.35...0.55).contains(flip.settlingTime()))
        }
    }
}

@Suite("Now Playing and timers")
struct ContentMathTests {
    @Test func positionAdvancesOnlyWhilePlaying() {
        var content = NowPlayingContent(title: "t", artist: "a", isPlaying: true, duration: 100, elapsed: 10, elapsedAnchor: now)
        #expect(content.position(at: now.addingTimeInterval(5)) == 15)
        #expect(content.position(at: now.addingTimeInterval(500)) == 100)
        content.isPlaying = false
        #expect(content.position(at: now.addingTimeInterval(5)) == 10)
    }

    @Test func thePositionIsSpokenInWholeSeconds() {
        func spoken(_ elapsed: Double, of duration: Double?) -> String {
            NowPlayingContent(title: "t", artist: "a", isPlaying: false, duration: duration, elapsed: elapsed, elapsedAnchor: now)
                .spokenPosition(at: now)
        }
        #expect(spoken(65.9, of: 214.2) == "1 minute, 5 seconds of 3 minutes, 34 seconds")
        #expect(spoken(0, of: 7200) == "0 seconds of 2 hours")
        #expect(spoken(65, of: nil) == "1 minute, 5 seconds")
        #expect(spoken(65, of: 0) == "0 seconds")
    }

    @Test func timerProgressAndPause() {
        let running = TimerContent(label: "Tea", duration: 60, endsAt: now.addingTimeInterval(30))
        #expect(running.remaining(at: now) == 30)
        #expect(running.progress(at: now) == 0.5)
        let paused = TimerContent(label: "Tea", duration: 60, phase: .paused(remaining: 45))
        #expect(paused.remaining(at: now.addingTimeInterval(1000)) == 45)
    }

    @Test(arguments: [(300, 299.6), (300, 0.4), (90.5, 90.5), (0.2, 0.1)] as [(TimeInterval, TimeInterval)])
    func aRunningTimerBeatsOnWholeSecondsLeft(duration: TimeInterval, remaining: TimeInterval) throws {
        let timer = TimerContent(label: "Tea", duration: duration, endsAt: now.addingTimeInterval(remaining))
        let beat = try #require(timer.beat)
        let seconds = timer.remaining(at: beat)
        #expect(abs(seconds - seconds.rounded()) < 0.001)
        // A schedule that began later would show nothing until then.
        #expect(beat <= now)
    }

    @Test func aCountdownIsEmptyOnceItsEndHasPassed() {
        #expect(ClosedRange.countdown(to: now.addingTimeInterval(30), from: now) == now...now.addingTimeInterval(30))
        #expect(ClosedRange.countdown(to: now, from: now) == now...now)
        #expect(ClosedRange.countdown(to: now.addingTimeInterval(-30), from: now) == now...now)
    }

    @Test func aPausedPlayheadAndTimerDoNotTick() {
        var content = NowPlayingContent(title: "t", artist: "a", isPlaying: true, duration: 100, elapsed: 10, elapsedAnchor: now)
        #expect(content.showsMovingPlayhead)
        content.isPlaying = false
        #expect(!content.showsMovingPlayhead)
        #expect(content.position(at: now.addingTimeInterval(30)) == 10)

        let running = TimerContent(label: "Tea", duration: 60, endsAt: now.addingTimeInterval(30))
        #expect(running.beat != nil)
        let paused = TimerContent(label: "Tea", duration: 60, phase: .paused(remaining: 45))
        #expect(paused.beat == nil)
        let finished = TimerContent(label: "Tea", duration: 60, phase: .finished)
        #expect(finished.beat == nil)
    }

    /// `isQuiet` changes the watch, so the call stays outside `#expect`.
    private func quiet(_ watch: inout PlayheadWatch, _ sample: PlayheadSample, sameItem: Bool = true) -> Bool {
        watch.isQuiet(sample, sameItem: sameItem)
    }

    @Test func routinePlayheadSamplesStayQuiet() {
        let pause = PlayheadSample(playing: false, elapsed: 10, timestamp: 100, rate: 0)

        var still = PlayheadWatch()
        #expect(!quiet(&still, pause))
        #expect(quiet(&still, PlayheadSample(playing: false, elapsed: 10, timestamp: 130, rate: 0)))

        // Pause at 10, and five seconds later the playhead is at 15. That one jump is published.
        // Elapsed that then stays put is quiet.
        var sought = PlayheadWatch()
        #expect(!quiet(&sought, pause))
        #expect(!quiet(&sought, PlayheadSample(playing: false, elapsed: 15, timestamp: 105, rate: 0)))
        #expect(quiet(&sought, PlayheadSample(playing: false, elapsed: 15, timestamp: 110, rate: 0)))

        var drift = PlayheadWatch()
        #expect(!quiet(&drift, pause))
        #expect(!quiet(&drift, PlayheadSample(playing: false, elapsed: 15, timestamp: 105, rate: 0)))
        #expect(quiet(&drift, PlayheadSample(playing: false, elapsed: 20, timestamp: 110, rate: 0)))
        #expect(quiet(&drift, PlayheadSample(playing: false, elapsed: 40, timestamp: 130, rate: 0)))

        var jump = PlayheadWatch()
        #expect(!quiet(&jump, pause))
        #expect(!quiet(&jump, PlayheadSample(playing: false, elapsed: 40, timestamp: 100.1, rate: 0)))
        #expect(!quiet(&jump, PlayheadSample(playing: false, elapsed: -5, timestamp: 115, rate: 0)))

        var untimed = PlayheadWatch()
        #expect(!quiet(&untimed, pause))
        #expect(!quiet(&untimed, PlayheadSample(playing: false, elapsed: 11, timestamp: 100, rate: 0)))

        let start = PlayheadSample(playing: true, elapsed: 10, timestamp: 100, rate: 1)
        var playing = PlayheadWatch()
        #expect(!quiet(&playing, start))
        #expect(quiet(&playing, PlayheadSample(playing: true, elapsed: 12, timestamp: 102, rate: 1)))
        #expect(!quiet(&playing, PlayheadSample(playing: true, elapsed: 14, timestamp: 102, rate: 1)))
        #expect(!quiet(&playing, PlayheadSample(playing: false, elapsed: 12, timestamp: 102, rate: 0)))

        var rate = PlayheadWatch()
        #expect(!quiet(&rate, start))
        #expect(!quiet(&rate, PlayheadSample(playing: true, elapsed: 12, timestamp: 102, rate: 1.5)))

        // Measured from the last published sample, so a slow drift cannot hide inside the tolerance.
        var anchored = PlayheadWatch()
        #expect(!quiet(&anchored, start))
        #expect(quiet(&anchored, PlayheadSample(playing: true, elapsed: 10.6, timestamp: 101, rate: 1)))
        #expect(quiet(&anchored, PlayheadSample(playing: true, elapsed: 11.2, timestamp: 102, rate: 1)))
        #expect(!quiet(&anchored, PlayheadSample(playing: true, elapsed: 11.8, timestamp: 103, rate: 1)))

        var otherItem = PlayheadWatch()
        #expect(!quiet(&otherItem, pause))
        #expect(!quiet(&otherItem, PlayheadSample(playing: false, elapsed: 10, timestamp: 130, rate: 0), sameItem: false))
    }

    @Test func aSeekFromThisProcessIsNeverQuiet() {
        var watch = PlayheadWatch()
        #expect(!quiet(&watch, PlayheadSample(playing: false, elapsed: 10, timestamp: 100, rate: 0)))
        #expect(!quiet(&watch, PlayheadSample(playing: false, elapsed: 15, timestamp: 105, rate: 0)))
        watch.sentSeek(to: 20)
        // The second clock-matching step would be drift, and it is the seek's answer.
        #expect(!quiet(&watch, PlayheadSample(playing: false, elapsed: 20, timestamp: 110, rate: 0)))
        #expect(watch.awaitingSeek == nil)
        // The walk starts over: the next step is published, and the one after it is quiet.
        #expect(!quiet(&watch, PlayheadSample(playing: false, elapsed: 25, timestamp: 115, rate: 0)))
        #expect(quiet(&watch, PlayheadSample(playing: false, elapsed: 30, timestamp: 120, rate: 0)))

        var late = PlayheadWatch()
        #expect(!quiet(&late, PlayheadSample(playing: false, elapsed: 10, timestamp: 100, rate: 0)))
        late.sentSeek(to: 15)
        #expect(quiet(&late, PlayheadSample(playing: false, elapsed: 10, timestamp: 104, rate: 0)))
        #expect(late.awaitingSeek == 15)
        #expect(!quiet(&late, PlayheadSample(playing: false, elapsed: 15, timestamp: 105, rate: 0)))
        #expect(late.awaitingSeek == nil)

        var ignored = PlayheadWatch()
        ignored.sentSeek(to: -.infinity)
        #expect(ignored.awaitingSeek == nil)
    }

    /// Some players report a paused playhead that walks on with the clock, several times a second.
    @Test func aPausedPlayheadThatWalksIsQuietHoweverOftenItIsReported() {
        for interval in [0.1, 0.5, 0.9, 1, 3] {
            var watch = PlayheadWatch()
            let published = stride(from: 0.0, through: 60, by: interval).filter { time in
                let sample = PlayheadSample(playing: false, elapsed: 40 + time, timestamp: 1_000 + time, rate: 0)
                return !quiet(&watch, sample)
            }
            // The pause itself, and the first step, which looks like a seek.
            #expect(published.count == 2, "every \(interval) s: \(published)")
        }
    }

    /// Reports come a little early or late, so a step of a second can read as a little less than one.
    @Test func aPausedPlayheadThatWalksUnevenlyIsQuiet() {
        var watch = PlayheadWatch()
        let published = (0...60).filter { step in
            let elapsed = 40 + Double(step) * 0.98
            return !quiet(&watch, PlayheadSample(playing: false, elapsed: elapsed, timestamp: 1_000 + Double(step), rate: 0))
        }
        #expect(published.count == 2, "\(published)")
    }

    /// Once the playhead has stood still, a jump that happens to match the clock is a seek again.
    @Test func aSeekAfterThePlayheadStoppedWalkingIsPublished() {
        var watch = PlayheadWatch()
        for time in stride(from: 0.0, through: 5, by: 0.5) {
            _ = quiet(&watch, PlayheadSample(playing: false, elapsed: 40 + time, timestamp: 1_000 + time, rate: 0))
        }
        let stood = [6.0, 6.5, 7].map { quiet(&watch, PlayheadSample(playing: false, elapsed: 45, timestamp: 1_000 + $0, rate: 0)) }
        #expect(stood == [true, true, true])
        let sought = quiet(&watch, PlayheadSample(playing: false, elapsed: 49, timestamp: 1_009, rate: 0))
        #expect(!sought)
    }
}

@Suite("Shell animation")
struct ShellAnimationTests {
    private func track(_ title: String, playing: Bool, elapsed: Double, artwork: String = "cover") -> Activity {
        Activity(id: "music", source: "nowplaying", priority: playing ? .active : .ambient,
                 content: .nowPlaying(NowPlayingContent(title: title, artist: "A", album: "L", isPlaying: playing,
                                                        duration: 200, elapsed: elapsed, elapsedAnchor: now,
                                                        artworkID: artwork)),
                 startedAt: now)
    }

    @Test func playAndPauseAnimateOnlyWhereAControlDrawsThem() {
        let playing = track("Spring", playing: true, elapsed: 5)
        let paused = track("Spring", playing: false, elapsed: 5)
        let compactPlaying = Presentation.compact(primary: playing, secondary: nil)
        let compactPaused = Presentation.compact(primary: paused, secondary: nil)
        #expect(!compactPaused.needsContentAnimation(from: compactPlaying))
        #expect(!Presentation.peek(paused).needsContentAnimation(from: .peek(playing)))
        let openPlaying = Presentation.expanded(page: .activity("music"), activity: playing)
        let openPaused = Presentation.expanded(page: .activity("music"), activity: paused)
        #expect(openPaused.needsContentAnimation(from: openPlaying))
    }

    @Test func aTitleChangeAnimatesAndAPlayheadDoesNot() {
        let playing = track("Spring", playing: true, elapsed: 5)
        let renamed = track("Interrupt", playing: true, elapsed: 0)
        #expect(Presentation.compact(primary: renamed, secondary: nil)
            .needsContentAnimation(from: .compact(primary: playing, secondary: nil)))
        let later = track("Spring", playing: true, elapsed: 9)
        #expect(!Presentation.compact(primary: later, secondary: nil)
            .needsContentAnimation(from: .compact(primary: playing, secondary: nil)))
        let open = Presentation.expanded(page: .activity("music"), activity: playing)
        let openLater = Presentation.expanded(page: .activity("music"), activity: later)
        #expect(!openLater.needsContentAnimation(from: open))
        #expect(Presentation.expanded(page: .home, activity: nil).needsContentAnimation(from: open))
    }

    @Test func aHudChangeAnimates() {
        let quiet = Presentation.hud(HUDState(kind: .volume, level: 0.2))
        let loud = Presentation.hud(HUDState(kind: .volume, level: 0.8))
        #expect(loud.needsContentAnimation(from: quiet))
    }
}

@Suite("Progress rings")
struct ProgressRingMotionTests {
    @Test func reduceMotionSetsProgressAtOnce() {
        #expect(MotionSystem(reduceMotion: true).progressSpring == nil)
        for preset in MotionPreset.all {
            let spring = MotionSystem(preset: preset).progressSpring
            #expect(spring?.overshoot == 0)
        }
    }
}

@Suite("Page buttons")
struct PageButtonLayoutTests {
    private let templates: [ActivityContent.Template?] = [nil] + ActivityContent.Template.allCases.map { $0 }

    @Test func aWideNotchLeavesRoomForFewerButtons() {
        let wide = NotchMetrics(width: 230, height: 32, hasNotch: true)
        #expect(IslandLayout.pageButtonSlots(notch: wide) == 2)
        #expect(IslandLayout.pageButtonSlots(notch: notch) == 4)
        // Six pages on the wide notch: one button and the overflow menu.
        let split = IslandLayout.pageButtonSplit(pageCount: 6, slots: IslandLayout.pageButtonSlots(notch: wide))
        #expect(split.direct == 1 && split.overflow)
    }

    @Test(arguments: [150.0, 179, 200, 230, 260, 300])
    func buttonsNeverReachTheNotch(notchWidth: Double) {
        let metrics = NotchMetrics(width: notchWidth, height: 32, hasNotch: true)
        for template in templates {
            let width = IslandLayout.expandedSize(for: template, notch: metrics).width
            for pages in 1...12 {
                let row = IslandLayout.pageButtonRow(pageWidth: width, pageCount: pages, notch: metrics)
                let notchRight = (width + notchWidth) / 2
                #expect(row.lowerBound >= notchRight + IslandLayout.pageButtonNotchClearance - 1e-9,
                        "template \(String(describing: template)), \(pages) pages")
            }
        }
    }

    /// The island is centred on the notch, so a button's place on screen is its distance from the
    /// page's middle. A second click must not land on the button's neighbour.
    @Test(arguments: OpenSize.allCases)
    func buttonsStayInPlaceWhenThePageChanges(openSize: OpenSize) {
        for metrics in [notch, .simulated(menuBarHeight: 24), NotchMetrics(width: 300, height: 32, hasNotch: true)] {
            for pages in 2...6 {
                let places = Set(templates.map { template in
                    let width = IslandLayout.expandedSize(for: template, notch: metrics, openSize: openSize).width
                    let row = IslandLayout.pageButtonRow(pageWidth: width, pageCount: pages, notch: metrics, openSize: openSize)
                    return [row.lowerBound - width / 2, row.upperBound - width / 2]
                })
                #expect(places.count == 1, "\(pages) pages beside a \(metrics.width) pt notch: \(places)")
            }
        }
    }

    @Test func splitFoldsTheRestIntoTheLastSlot() {
        #expect(IslandLayout.pageButtonSplit(pageCount: 1, slots: 5) == (0, false))
        #expect(IslandLayout.pageButtonSplit(pageCount: 5, slots: 5) == (5, false))
        #expect(IslandLayout.pageButtonSplit(pageCount: 6, slots: 5) == (4, true))
        #expect(IslandLayout.pageButtonSplit(pageCount: 3, slots: 1) == (0, true))
        #expect(IslandLayout.pageButtonSlots(notch: NotchMetrics(width: 179, height: 32, hasNotch: true)) <= IslandLayout.maximumPageButtons)
    }

    @Test(arguments: Array(stride(from: 150.0, through: 320, by: 10)))
    func everyPageIsReachableBesideAnyNotch(notchWidth: Double) {
        let metrics = NotchMetrics(width: notchWidth, height: 32, hasNotch: true)
        let slots = IslandLayout.pageButtonSlots(notch: metrics)
        #expect(slots >= 1, "notch \(notchWidth)")
        for pages in 1...8 {
            let split = IslandLayout.pageButtonSplit(pageCount: pages, slots: slots)
            if pages == 1 {
                // The only page is the one showing.
                #expect(split.direct == 0 && !split.overflow)
                continue
            }
            let inMenu = split.overflow ? pages - split.direct : 0
            #expect(split.direct + inMenu == pages, "notch \(notchWidth), \(pages) pages")
            #expect(split.direct + (split.overflow ? 1 : 0) <= slots)
            for template in templates {
                let width = IslandLayout.expandedSize(for: template, notch: metrics).width
                let row = IslandLayout.pageButtonRow(pageWidth: width, pageCount: pages, notch: metrics)
                let notchRight = (width + notchWidth) / 2
                #expect(row.lowerBound >= notchRight + IslandLayout.pageButtonNotchClearance - 1e-9,
                        "notch \(notchWidth), template \(String(describing: template)), \(pages) pages")
                #expect(row.upperBound <= width)
            }
        }
    }

    @Test func aVeryWideNotchWidensNarrowPagesAndTheCanvasHoldsThem() {
        let metrics = NotchMetrics(width: 320, height: 32, hasNotch: true)
        let layout = IslandLayout(notch: metrics)
        let battery = IslandLayout.expandedSize(for: .battery, notch: metrics)
        #expect(battery.width == IslandLayout.minimumExpandedWidth(notch: metrics))
        for template in templates {
            let size = IslandLayout.expandedSize(for: template, notch: metrics)
            #expect(size.width <= layout.canvasSize.width && size.height <= layout.canvasSize.height)
        }
        // A usual notch keeps the hand-tuned sizes.
        #expect(IslandLayout.expandedSize(for: .battery, notch: notch).width == 370)
    }
}
