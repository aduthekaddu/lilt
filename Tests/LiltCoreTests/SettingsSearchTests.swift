import Testing
@testable import LiltCore

@Suite("Settings search")
struct SettingsSearchTests {
    private func rank(_ query: String, _ title: String = "Haptic feedback", words: String = "vibration trackpad tick", page: String = "Island") -> Int? {
        SettingsSearch.rank(query, title: title, words: words, page: page)
    }

    @Test func theStartOfAnyWordFindsIt() {
        for query in ["hap", "Haptic", "feed", "haptic feed", "VIBRATION", "tick island", "  isl "] { #expect(rank(query) != nil, "\(query)") }
        for query in ["", " ", "sound", "haptic sound", "aptic x"] { #expect(rank(query) == nil, "\(query)") }
    }

    @Test func theTitleComesBeforeOtherWordsAndThosesBeforeThePage() throws {
        let title = try #require(rank("haptic")), inside = try #require(rank("feedback")), word = try #require(rank("trackpad")), page = try #require(rank("island"))
        #expect(title < inside && inside < word && word < page)
    }

    @Test func oneSlipIsForgivenInALongerWord() {
        for query in ["hapitc", "haptc", "hapttic", "haptix", "feedbck", "trakpad"] { #expect(rank(query) != nil, "\(query)") }
        for query in ["hop", "hpxic", "fdbck"] { #expect(rank(query) == nil, "\(query)") }
        // A right word is never behind a wrong one.
        #expect(rank("vibration")! < rank("vibratoin")!)
    }

    @Test func accentsAndCaseDoNotMatter() {
        #expect(rank("cafe", "Café") != nil)
        #expect(rank("CAFÉ", "cafe") != nil)
    }
}
