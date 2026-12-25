import Foundation
import Testing
@testable import LiltCore

@Suite("Track names")
struct TrackNamesTests {
    private func lines(_ title: String, _ artist: String, _ album: String, app: String? = "Radio App") -> [String]? {
        TrackNames(title: title, artist: artist, album: album, app: { app }).map { [$0.title, $0.artist, $0.album] }
    }

    @Test func aTitleKeepsEveryLineInItsPlace() {
        #expect(lines("Song", "Artist", "Album") == ["Song", "Artist", "Album"])
        #expect(lines("Song", "", "Album") == ["Song", "", "Album"])
        #expect(lines("Song", "", "") == ["Song", "", ""])
    }

    @Test func theFirstWordsThereAreTakeTheTitleLineAndAreNotRepeated() {
        #expect(lines("", "Artist", "Album") == ["Artist", "", "Album"])
        #expect(lines("", "", "Album") == ["Album", "", ""])
        #expect(lines("", "", "") == ["Radio App", "", ""])
    }

    @Test func blanksAreNotWords() {
        #expect(lines("  ", "\n", " Album") == [" Album", "", ""])
        #expect(lines("Song", " ", "\t") == ["Song", "", ""])
        #expect(lines("", " ", "", app: " ") == nil)
    }

    @Test func withoutAnyNameThereIsNoTrack() {
        #expect(lines("", "", "", app: nil) == nil)
    }
}

@Suite("Items without words")
struct UnnamedItemTests {
    private let radio = "com.example.radio"

    @Test func anItemWithWordsCountsAtOnce() {
        var item = UnnamedItem()
        for playing in [true, false] {
            let found = item.reported(isNamed: true, app: nil, playing: playing, at: 10)
            #expect(found == .item)
        }
    }

    /// The gap between two tracks: the words are gone for half a second while the player still plays.
    @Test func aShortGapBetweenTracksIsNothing() {
        var item = UnnamedItem()
        _ = item.reported(isNamed: true, app: radio, playing: true, at: 10)
        let gap = item.reported(isNamed: false, app: radio, playing: true, at: 20)
        let stillGap = item.reported(isNamed: false, app: radio, playing: true, at: 20.5)
        #expect(gap == .nothing(lookAgainIn: 1))
        #expect(stillGap == .nothing(lookAgainIn: 0.5))
        let next = item.reported(isNamed: true, app: radio, playing: true, at: 20.6)
        #expect(next == .item)
        // The next gap waits its own second.
        let nextGap = item.reported(isNamed: false, app: radio, playing: true, at: 21.2)
        #expect(nextGap == .nothing(lookAgainIn: 1))
    }

    @Test func anItemThatPlaysOnWithoutWordsCountsAndCanBePausedAndResumed() {
        var item = UnnamedItem()
        _ = item.reported(isNamed: false, app: radio, playing: true, at: 10)
        let findings = [(true, 11.0), (false, 12), (false, 60), (true, 61)].map { playing, time in
            item.reported(isNamed: false, app: radio, playing: playing, at: time)
        }
        #expect(findings == [.item, .item, .item, .item])
    }

    /// An open player with nothing loaded.
    @Test func anItemThatNeverPlayedIsNothing() {
        var item = UnnamedItem()
        for time in [10.0, 12, 60] {
            let found = item.reported(isNamed: false, app: radio, playing: false, at: time)
            #expect(found == .nothing(lookAgainIn: nil))
        }
    }

    /// The other app does not take over the time the first one waited.
    @Test func anotherAppDuringTheWaitWaitsItsOwnSecond() {
        var item = UnnamedItem()
        _ = item.reported(isNamed: false, app: radio, playing: true, at: 10)
        let other = item.reported(isNamed: false, app: "com.example.other", playing: true, at: 10.75)
        #expect(other == .nothing(lookAgainIn: 1))
        let soon = item.reported(isNamed: false, app: "com.example.other", playing: true, at: 11.25)
        #expect(soon == .nothing(lookAgainIn: 0.5))
    }

    @Test func anotherAppAndAClearedPlayerStartOver() {
        var item = UnnamedItem()
        _ = item.reported(isNamed: false, app: radio, playing: true, at: 10)
        _ = item.reported(isNamed: false, app: radio, playing: true, at: 11)
        let other = item.reported(isNamed: false, app: "com.example.other", playing: true, at: 12)
        #expect(other == .nothing(lookAgainIn: 1))
        let cleared = item.reported(isNamed: false, app: nil, playing: true, at: 12.5)
        #expect(cleared == .nothing(lookAgainIn: nil))
        let back = item.reported(isNamed: false, app: radio, playing: true, at: 13)
        #expect(back == .nothing(lookAgainIn: 1))
    }

    /// The app's name arrives before the island gives up on the track that lost its words.
    @Test func theHoldEndsWithinTheEmptyGrace() {
        #expect(UnnamedItem.hold < NowPlayingPresence().emptyGrace)
    }
}
