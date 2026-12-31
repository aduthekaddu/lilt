import Foundation
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Players that never show")
struct IgnoredPlayerTests {
    /// The helper sends each cover once, and that was while nobody wanted it.
    @Test func aPlayerThatIsTakenBackHasItsCover() throws {
        let island = Island()
        var video = Track.interruptible
        video.bundle = "browser"
        island.source.rules = NowPlayingRules(ignored: ["browser"])
        island.play(.notch)
        let cover = CoverShown(island.artwork)
        island.play(video, after: 1)
        #expect(island.model.activities[NowPlayingSource.activityID] == nil)
        // The song's page is still fading out, with its own cover.
        #expect(CoverShown(island.artwork) == cover)
        #expect(island.source.player == nil)

        island.source.rules = NowPlayingRules()
        guard case .nowPlaying(let shown)? = island.model.activities[NowPlayingSource.activityID]?.content else {
            Issue.record("The video does not show.")
            return
        }
        #expect(shown.title == video.title)
        #expect(CoverShown(island.artwork) != cover)
    }

    /// Two builds of one app can be chosen together.
    @Test func anAppIsOnTheListOnce() {
        let preferences = Preferences(defaults: MemoryDefaults())
        for app in ["browser", "music", "browser"] { preferences.ignorePlayer(app) }
        #expect(preferences.ignoredPlayers == ["browser", "music"])
    }

    @Test func theChoiceIsKept() {
        let defaults = MemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.ignoredPlayers.isEmpty && preferences.pausedLinger == 20)
        preferences.ignoredPlayers = ["browser"]
        preferences.pausedLinger = 0
        #expect(Preferences(defaults: defaults).ignoredPlayers == ["browser"])
        #expect(Preferences(defaults: defaults).pausedLinger == 0)
        // Written by hand, or by another version.
        defaults.set(17.5, forKey: "pausedLinger")
        #expect(Preferences(defaults: defaults).pausedLinger == 20)
    }
}
