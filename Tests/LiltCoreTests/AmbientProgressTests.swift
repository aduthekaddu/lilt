import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 830_000_000)

@Suite("Ambient progress hairline")
struct AmbientProgressTests {
    @Test func nowPlayingProgressTicksOnlyWhilePlayingWithPositiveDuration() {
        let playing = Activity(id: "music", source: "nowplaying", priority: .active,
                               content: .nowPlaying(NowPlayingContent(title: "Track", artist: "A", isPlaying: true, duration: 200, elapsed: 50, elapsedAnchor: t0)),
                               startedAt: t0)
        let compact = Presentation.compact(primary: playing, secondary: nil)
        let progress = AmbientProgress.from(compact)
        #expect(progress != nil)
        #expect(progress?.ticks == true)
        #expect(abs((progress?.fraction(at: t0) ?? 0) - 0.25) < 0.001)
        #expect(abs((progress?.fraction(at: t0.addingTimeInterval(50)) ?? 0) - 0.5) < 0.001)

        let paused = Activity(id: "music", source: "nowplaying", priority: .active,
                              content: .nowPlaying(NowPlayingContent(title: "Track", artist: "A", isPlaying: false, duration: 200, elapsed: 50, elapsedAnchor: t0)),
                              startedAt: t0)
        let pausedProgress = AmbientProgress.from(.compact(primary: paused, secondary: nil))
        #expect(pausedProgress != nil)
        #expect(pausedProgress?.ticks == false)
        #expect(abs((pausedProgress?.fraction(at: t0.addingTimeInterval(50)) ?? 0) - 0.25) < 0.001)

        let stream = Activity(id: "radio", source: "nowplaying", priority: .active,
                              content: .nowPlaying(NowPlayingContent(title: "Live", artist: "Radio", isPlaying: true, duration: nil, elapsed: 12, elapsedAnchor: t0)),
                              startedAt: t0)
        #expect(AmbientProgress.from(.compact(primary: stream, secondary: nil)) == nil)
    }

    @Test func timerProgressTicksOnlyWhileRunningAndHidesWhenFinishedOrStopped() {
        let running = Activity(id: "t1", source: "timer", priority: .active,
                               content: .timer(TimerContent(label: "Tea", duration: 100, endsAt: t0.addingTimeInterval(60))),
                               startedAt: t0)
        let runningProgress = AmbientProgress.from(.compact(primary: running, secondary: nil))
        #expect(runningProgress != nil)
        #expect(runningProgress?.ticks == true)
        #expect(runningProgress?.beat != nil)
        #expect(abs((runningProgress?.fraction(at: t0) ?? 0) - 0.4) < 0.01)

        let paused = Activity(id: "t2", source: "timer", priority: .active,
                              content: .timer(TimerContent(label: "Tea", duration: 100, phase: .paused(remaining: 25))),
                              startedAt: t0)
        let pausedProgress = AmbientProgress.from(.compact(primary: paused, secondary: nil))
        #expect(pausedProgress != nil)
        #expect(pausedProgress?.ticks == false)
        #expect(abs((pausedProgress?.fraction(at: t0) ?? 0) - 0.75) < 0.01)

        let finished = Activity(id: "t3", source: "timer", priority: .urgent,
                                content: .timer(TimerContent(label: "Tea", duration: 100, phase: .finished)),
                                startedAt: t0)
        #expect(AmbientProgress.from(.peek(finished)) == nil)

        let stopped = Activity(id: "t4", source: "timer", priority: .active,
                               content: .timer(TimerContent(label: "Tea", duration: 100, phase: .stopped(remaining: 40))),
                               startedAt: t0)
        #expect(AmbientProgress.from(.compact(primary: stopped, secondary: nil)) == nil)
    }

    @Test func genericDeterminateProgressClampsAndNeverTicks() {
        let blue = ActivityColor(red: 0.25, green: 0.55, blue: 1.0)
        let copy = Activity(id: "copy", source: "external:cli", priority: .active,
                            content: .generic(GenericContent(title: "Backup", symbol: "externaldrive", progress: 0.65, accent: blue)),
                            startedAt: t0)
        let progress = AmbientProgress.from(.compact(primary: copy, secondary: nil))
        #expect(progress != nil)
        #expect(progress?.ticks == false)
        #expect(abs((progress?.fraction(at: t0) ?? 0) - 0.65) < 0.001)

        let overflow = Activity(id: "over", source: "external:cli", priority: .active,
                                content: .generic(GenericContent(title: "Done", symbol: "checkmark", progress: 1.8)),
                                startedAt: t0)
        #expect(AmbientProgress.from(.compact(primary: overflow, secondary: nil))?.fraction(at: t0) == 1.0)

        let nan = Activity(id: "nan", source: "external:cli", priority: .active,
                           content: .generic(GenericContent(title: "Bad", symbol: "xmark", progress: .nan)),
                           startedAt: t0)
        #expect(AmbientProgress.from(.compact(primary: nan, secondary: nil)) == nil)

        let indeterminate = Activity(id: "ind", source: "external:cli", priority: .active,
                                     content: .generic(GenericContent(title: "Sync", symbol: "arrow.triangle.2.circlepath")),
                                     startedAt: t0)
        #expect(AmbientProgress.from(.compact(primary: indeterminate, secondary: nil)) == nil)
    }

    @Test func dormantHiddenHudExpandedAndNonProgressTemplatesProduceNil() {
        let music = Activity(id: "music", source: "nowplaying", priority: .active,
                             content: .nowPlaying(NowPlayingContent(title: "Track", artist: "A", isPlaying: true, duration: 120, elapsed: 30, elapsedAnchor: t0)),
                             startedAt: t0)
        let battery = Activity(id: "battery", source: "battery", priority: .ambient,
                               content: .battery(BatteryContent(level: 0.8, isCharging: true, isPluggedIn: true, event: .chargingStarted)),
                               startedAt: t0)

        #expect(AmbientProgress.from(.hidden) == nil)
        #expect(AmbientProgress.from(.dormant) == nil)
        #expect(AmbientProgress.from(.hud(HUDState(kind: .volume, level: 0.5))) == nil)
        #expect(AmbientProgress.from(.expanded(page: .activity(music.id), activity: music)) == nil)
        #expect(AmbientProgress.from(.compact(primary: battery, secondary: nil)) == nil)
    }
}
