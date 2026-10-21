import Testing
@testable import LiltCore

@Suite("Partial archives")
struct PartialArchivesTests {
    @Test func onlyRecordedHiddenArchiveNamesAreRemovable() {
        #expect(PartialArchives.isPartial("/Volumes/Disk/.lilt-archive-a1B2c3"))
        #expect(!PartialArchives.isPartial("/Volumes/Disk/.lilt-archive-"))
        #expect(!PartialArchives.isPartial("/Volumes/Disk/report.zip"))
        #expect(!PartialArchives.isPartial("/Volumes/Disk/.lilt-archive-x/report.zip"))
        #expect(!PartialArchives.isPartial(".lilt-archive-abc"))
    }

    @Test func aPublishedArchiveIsForgotten() {
        var archives = PartialArchives(saved: [])
        archives.record("/V/.lilt-archive-111111")
        #expect(archives.saved == ["/V/.lilt-archive-111111"])
        archives.forget("/V/.lilt-archive-111111")
        #expect(archives.saved.isEmpty)
        #expect(archives.takeLive().isEmpty)
    }

    @Test func leftoversAreTakenOnceAndFilteredByName() {
        var archives = PartialArchives(saved: ["/V/.lilt-archive-aaaaaa", "/Users/me/Documents/Thesis.pdf"])
        archives.record("/W/.lilt-archive-bbbbbb")
        #expect(archives.takeLeftovers() == ["/V/.lilt-archive-aaaaaa"])
        #expect(archives.takeLeftovers().isEmpty)
        // A copy still being written by this run survives the sweep of the earlier run's files.
        #expect(archives.saved == ["/W/.lilt-archive-bbbbbb"])
        #expect(archives.takeLive() == ["/W/.lilt-archive-bbbbbb"])
        #expect(archives.saved.isEmpty)
    }
}
