import Testing
@testable import LiltCore

@Suite("File naming")
struct FileNamingTests {
    @Test func numbersBeforeTheExtension() {
        #expect(FileNaming.numbered("report.txt", 1) == "report.txt")
        #expect(FileNaming.numbered("report.txt", 2) == "report 2.txt")
        #expect(FileNaming.numbered("Photos", 3) == "Photos 3")
        #expect(FileNaming.numbered("Archive.zip", 2) == "Archive 2.zip")
    }

    @Test func sameNamesFromDifferentFoldersAllSurvive() {
        let names = FileNaming.uniqueNames(["report.txt", "report.txt", "notes.md", "report.txt"])
        #expect(names == ["report.txt", "report 2.txt", "notes.md", "report 3.txt"])
        #expect(Set(names.map { $0.lowercased() }).count == names.count)
    }

    @Test func numberedNamesDoNotCollideWithRealOnes() {
        let names = FileNaming.uniqueNames(["a.txt", "a 2.txt", "a.txt", "A.TXT"])
        #expect(names == ["a.txt", "a 2.txt", "a 3.txt", "A 4.TXT"])
        #expect(Set(names.map { $0.lowercased() }).count == names.count)
    }
}
