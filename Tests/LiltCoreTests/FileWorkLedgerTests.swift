import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Suite("File work ledger")
struct FileWorkLedgerTests {
    private func shown(_ effects: [FileWorkEffect]) -> (work: FileWork, alert: Bool)? {
        for case .publish(let activity, let alert) in effects { if case .files(let work) = activity.content { return (work, alert) } }
        return nil
    }

    private func deadline(_ effects: [FileWorkEffect]) -> Int? {
        for case .expire(_, let deadline, _) in effects { return deadline }
        return nil
    }

    @Test func aCutoutIsOnTheIslandFromItsStartToItsResult() throws {
        var ledger = FileWorkLedger()
        let started = ledger.reduce(.start(.removeBackground, files: ["/p/cat.jpg"]), now: now)
        let begun = try #require(shown(started))
        #expect(begun.work.title == "Removing the background" && begun.work.detail == "cat.jpg" && !begun.alert)
        #expect(started.contains(.run(begun.work)))

        let done = try #require(shown(ledger.reduce(.finished(1, .made(["/p/cat-cutout.png"], summary: "1.2 MB")), now: now)))
        #expect(done.alert)
        #expect(done.work.title == "Background removed" && done.work.detail == "cat-cutout.png · 1.2 MB")
        #expect(done.work.actions.map(\.id) == ["copy", "show", "undo"])
        #expect(ledger.running.isEmpty)
    }

    @Test func aQuickConversionSaysNothing() {
        var ledger = FileWorkLedger()
        let started = ledger.reduce(.start(.convertToJPEG, files: ["/p/a.png"]), now: now)
        #expect(shown(started) == nil)
        #expect(started.contains(.tellIfLong(1, after: 1)))
        #expect(ledger.reduce(.finished(1, .made(["/p/a.jpg"], summary: "Saved JPEG")), now: now).isEmpty)
        #expect(ledger.reduce(.tookLong(1), now: now).isEmpty)
    }

    @Test func aQuickMergeShowsWhatItLeftOut() throws {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.mergePDF, files: ["/one.pdf", "/locked.pdf"]), now: now)
        let result = FileWorkOutcome.made(["/both.pdf"], summary: "1 page PDF, 1 left out", leaving: [.needsPassword])
        let done = try #require(shown(ledger.reduce(.finished(1, result), now: now)))
        #expect(done.alert && done.work.detail.contains("1 left out"))
        #expect(done.work.made == ["/both.pdf"])
    }

    @Test func aLongOneShowsItselfAndItsResult() throws {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.compress, files: ["/p/film.mov"]), now: now)
        #expect(ledger.reduce(.progressed(1, 0.2), now: now).isEmpty)
        let late = try #require(shown(ledger.reduce(.tookLong(1), now: now)))
        #expect(late.work.detail == "film.mov" && late.work.progress == 0.2 && !late.alert)
        let done = try #require(shown(ledger.reduce(.finished(1, .made(["/p/film.zip"], summary: "Saved 3%")), now: now)))
        #expect(done.work.title == "Zipped" && done.alert)
    }

    @Test func aFailureIsAlwaysSaid() throws {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.convertToPNG, files: ["/p/torn.jpg"]), now: now)
        let failed = try #require(shown(ledger.reduce(.finished(1, .nothing([.failed])), now: now)))
        #expect(failed.alert && failed.work.title == "Couldn't convert torn.jpg")
        #expect(failed.work.actions.isEmpty)
    }

    /// A second press on the menu, or a second drop of the same files, makes no second file.
    @Test func theSameWorkIsNotStartedTwice() {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.removeBackground, files: ["/p/a.jpg", "/p/b.jpg"]), now: now)
        #expect(ledger.reduce(.start(.removeBackground, files: ["/p/b.jpg", "/p/a.jpg"]), now: now).isEmpty)
        #expect(ledger.running(.removeBackground, ["/p/b.jpg", "/p/a.jpg"])?.number == 1)
        // Another transform of them, or one of them alone, is something else.
        #expect(!ledger.reduce(.start(.copyText, files: ["/p/a.jpg", "/p/b.jpg"]), now: now).isEmpty)
        #expect(!ledger.reduce(.start(.removeBackground, files: ["/p/a.jpg"]), now: now).isEmpty)
        _ = ledger.reduce(.finished(1, .made(["/p/a-cutout.png"], summary: "")), now: now)
        #expect(!ledger.reduce(.start(.removeBackground, files: ["/p/a.jpg", "/p/b.jpg"]), now: now).isEmpty)
        // The pages of a PDF, and the words that are read, come in the order of the files.
        for kind in [FileTransformKind.mergePDF, .copyText] {
            #expect(!ledger.reduce(.start(kind, files: ["/p/1.pdf", "/p/2.pdf"]), now: now).isEmpty)
            #expect(!ledger.reduce(.start(kind, files: ["/p/2.pdf", "/p/1.pdf"]), now: now).isEmpty)
            #expect(ledger.reduce(.start(kind, files: ["/p/1.pdf", "/p/2.pdf"]), now: now).isEmpty)
        }
    }

    @Test func progressOnlyGoesForwardAndInWholePercents() throws {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.copyText, files: ["/p/book.pdf"]), now: now)
        #expect(try #require(shown(ledger.reduce(.progressed(1, 0.314), now: now))).work.progress == 0.31)
        #expect(ledger.reduce(.progressed(1, 0.3149), now: now).isEmpty)
        #expect(ledger.reduce(.progressed(1, 0.2), now: now).isEmpty)
        #expect(try #require(shown(ledger.reduce(.progressed(1, 7), now: now))).work.progress == 1)
    }

    /// macOS takes half a minute for its text reader the first time an app asks for it, and the bar stands at a half.
    @Test func theFirstReadingSaysWhyItStands() throws {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.copyText, files: ["/p/note.png"]), now: now)
        let moved = ledger.reduce(.progressed(1, 0.5), now: now)
        #expect(moved.contains(.tellIfStill(1, at: 0.5, after: 3)))
        #expect(ledger.reduce(.stoodStill(1, at: 0.4), now: now).isEmpty)
        let stands = try #require(shown(ledger.reduce(.stoodStill(1, at: 0.5), now: now)))
        #expect(stands.work.detail == "macOS prepares its text reader the first time." && stands.work.progress == 0.5 && !stands.alert)
        #expect(ledger.reduce(.stoodStill(1, at: 0.5), now: now).isEmpty)
        #expect(try #require(shown(ledger.reduce(.progressed(1, 0.6), now: now))).work.detail == "note.png")
        // Once it went on, a reading that stands is only slow.
        #expect(ledger.reduce(.stoodStill(1, at: 0.6), now: now).isEmpty)
        _ = ledger.reduce(.start(.copyText, files: ["/p/other.png"]), now: now)
        #expect(ledger.reduce(.progressed(2, 0.5), now: now).count == 1)
        #expect(ledger.reduce(.stoodStill(2, at: 0.5), now: now).isEmpty)
    }

    @Test func whatIsNeverPreparedForSaysNothingWhenItStands() {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.removeBackground, files: ["/p/cat.jpg"]), now: now)
        #expect(ledger.reduce(.progressed(1, 0.5), now: now).count == 1)
        // Stopped while it stood: macOS may not be ready, so the next one says it again.
        _ = ledger.reduce(.start(.copyText, files: ["/p/note.png"]), now: now)
        _ = ledger.reduce(.progressed(2, 0.5), now: now)
        #expect(shown(ledger.reduce(.stoodStill(2, at: 0.5), now: now)) != nil)
        _ = ledger.reduce(.dismiss(2), now: now)
        #expect(ledger.reduce(.stoodStill(2, at: 0.5), now: now).isEmpty)
        _ = ledger.reduce(.start(.copyText, files: ["/p/note.png"]), now: now)
        _ = ledger.reduce(.progressed(3, 0.5), now: now)
        #expect(shown(ledger.reduce(.stoodStill(3, at: 0.5), now: now))?.work.isPreparing == true)
    }

    @Test func stoppingEndsTheWorkAndWhatComesAfterIsIgnored() {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.removeBackground, files: ["/p/a.jpg"]), now: now)
        #expect(ledger.reduce(.dismiss(1), now: now) == [.stop(1), .end("transform.1")])
        #expect(ledger.reduce(.progressed(1, 0.9), now: now).isEmpty)
        #expect(ledger.reduce(.finished(1, .made(["/p/a-cutout.png"], summary: "")), now: now).isEmpty)
        #expect(ledger.reduce(.dismiss(1), now: now).isEmpty)
        // One that never showed leaves nothing to take away.
        _ = ledger.reduce(.start(.compress, files: ["/p/a.jpg"]), now: now)
        #expect(ledger.reduce(.dismiss(2), now: now) == [.stop(2)])
    }

    @Test func aResultStaysWhileItIsLookedAt() throws {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.copyText, files: ["/p/note.png"]), now: now)
        let first = try #require(deadline(ledger.reduce(.finished(1, .read(FileReading(text: "Hello there", areas: [], codes: []))), now: now)))
        #expect(ledger.reduce(.viewed(1, true), now: now).isEmpty)
        #expect(ledger.reduce(.expired(1, deadline: first), now: now).isEmpty)
        // From the page to half of Duo: one view is there before the other is gone.
        #expect(ledger.reduce(.viewed(1, true), now: now).isEmpty)
        #expect(ledger.reduce(.viewed(1, false), now: now).isEmpty)
        // It counts again from when the page is left. The old deadline ends nothing.
        let second = try #require(deadline(ledger.reduce(.viewed(1, false), now: now)))
        #expect(ledger.reduce(.expired(1, deadline: first), now: now).isEmpty)
        #expect(ledger.reduce(.expired(1, deadline: second), now: now) == [.end("transform.1")])
    }

    @Test func aPageLeftWhileItWorksDoesNotEndTheWork() {
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.copyText, files: ["/p/note.png"]), now: now)
        #expect(ledger.reduce(.viewed(1, true), now: now).isEmpty)
        #expect(ledger.reduce(.viewed(1, false), now: now).isEmpty)
        #expect(ledger.reduce(.expired(1, deadline: 0), now: now).isEmpty)
        #expect(ledger.running.count == 1)
    }

    /// Two at once would each take twice as long, and slow down whatever else uses the encoder.
    @Test func videosAreMadeOneAfterTheOther() throws {
        var ledger = FileWorkLedger()
        func runs(_ effects: [FileWorkEffect]) -> [Int] { effects.compactMap { if case .run(let work) = $0 { work.number } else { nil } } }
        #expect(runs(ledger.reduce(.start(.makeSmaller, files: ["/a.mov"]), now: now)) == [1])
        let second = ledger.reduce(.start(.saveSound, files: ["/b.mov"]), now: now)
        #expect(runs(second).isEmpty && shown(second)?.work.title == "Next in line")
        #expect(runs(ledger.reduce(.start(.makeGIF, files: ["/c.mov"]), now: now)).isEmpty)
        // A picture does not wait for them.
        #expect(runs(ledger.reduce(.start(.removeBackground, files: ["/d.jpg"]), now: now)) == [4])

        let next = ledger.reduce(.finished(1, .made(["/a-small.mp4"], summary: ""), saving: FileSaving(before: 1000, after: 105)), now: now)
        #expect(runs(next) == [2] && shown(next)?.work.saving?.percent == 90)
        #expect(ledger.work(2)?.isWaiting == false && ledger.work(3)?.isWaiting == true)
        // One that waits can be called off, and the one that runs too.
        #expect(runs(ledger.reduce(.dismiss(3), now: now)).isEmpty)
        #expect(runs(ledger.reduce(.start(.fit8MB, files: ["/e.mov"]), now: now)).isEmpty)
        #expect(runs(ledger.reduce(.dismiss(2), now: now)) == [5])
    }

    /// The page stays where it is, and the copy that is there is not given up for one that may never be finished.
    @Test func aVideoIsMadeInAnotherSizeOnTheSamePage() throws {
        let sizes = try #require(SizeChoice(MediaFacts(bytes: 72_000_000, duration: 60, width: 1920, height: 1080, frameRate: 30, videoRate: 9_000_000, audioRate: 128_000, channels: 2)))
        var ledger = FileWorkLedger()
        _ = ledger.reduce(.start(.makeSmaller, files: ["/a.mov"]), now: now)
        // Nothing to choose from before it is done.
        #expect(ledger.reduce(.resize(1, 10_000_000), now: now).isEmpty)
        _ = ledger.reduce(.finished(1, .made(["/a-small.mp4"], summary: ""), saving: FileSaving(before: 72_000_000, after: 30_000_000), sizes: sizes), now: now)
        let again = ledger.reduce(.resize(1, 10_000_000), now: now)
        #expect(shown(again)?.work.title == "Fitting it in 10 MB")
        guard case .run(let work) = again.last else { return #expect(Bool(false), "it does not run") }
        #expect(work.limit == 10_000_000 && work.activityID == FileWork.activityID(1))
        // Whoever asks for Make Smaller now does not mean this one.
        #expect(ledger.running(.makeSmaller, ["/a.mov"]) == nil)
        // It takes its turn like any other.
        #expect(ledger.reduce(.start(.makeGIF, files: ["/b.mov"]), now: now).count == 1)

        let back = ledger.reduce(.dismiss(1), now: now)
        let next = try #require(ledger.work(2))
        #expect(back.first == .stop(1) && back.contains(.run(next)))
        #expect(ledger.work(1)?.made == ["/a-small.mp4"] && ledger.work(1)?.saving?.after == 30_000_000)

        _ = ledger.reduce(.dismiss(2), now: now)
        _ = ledger.reduce(.resize(1, 1), now: now)
        #expect(ledger.work(1)?.limit == sizes.smallest)
        _ = ledger.reduce(.finished(1, .made(["/a-1.7MB.mp4"], summary: "")), now: now)
        #expect(ledger.work(1)?.sizes == sizes && ledger.work(1)?.made == ["/a-1.7MB.mp4"])
        // One that cannot be made says so, beside the copy that is still there.
        _ = ledger.reduce(.resize(1, 10_000_000), now: now)
        let failed = try #require(shown(ledger.reduce(.finished(1, .nothing([.noSpace])), now: now))).work
        #expect(failed.made == ["/a-1.7MB.mp4"] && failed.detail == "Not enough space on the disk for another size.")
        _ = ledger.reduce(.resize(1, 10_000_000), now: now)
        #expect(ledger.work(1)?.detail == "a.mov")
        _ = ledger.reduce(.dismiss(1), now: now)
        // Without its copy there is nothing to make in another size.
        #expect(try #require(shown(ledger.reduce(.keptChanged(1), now: now))).work.sizes == nil)
        // Closing the page now ends it.
        #expect(ledger.reduce(.dismiss(1), now: now) == [.end(FileWork.activityID(1))])
    }

    @Test func pagesStayInOrderByName() {
        #expect(FileTransformPlan.fittedName(of: "Clip.MOV", in: 3_400_000) == "Clip-3.4MB.mp4")
        #expect(FileTransformPlan.fittedName(of: "Clip.MOV", in: 850_000) == "Clip-850kB.mp4")
        #expect(FileTransformPlan.fittedName(of: String(repeating: "é", count: 125) + ".mov", in: 3_400_000).utf8.count <= 255)
        #expect(FileTransformPlan.pageName(of: "Report.pdf", page: 7, of: 124) == "Report 007.pdf")
        #expect(FileTransformPlan.pageName(of: "Report.pdf", page: 2, of: 3) == "Report 2.pdf")
        #expect(FileTransformPlan.outputFilename(for: .splitPDF, inputs: ["Report.pdf"]) == "Report pages")
        #expect(FileTransformPlan.outputFilename(for: .makeSmaller, inputs: ["song.wav"]) == "song-small.m4a")
        #expect(FileTransformPlan.outputFilename(for: .makeSmaller, inputs: ["Clip.MOV"]) == "Clip-small.mp4")
        // A film can be nothing but sound.
        #expect(FileTransformPlan.outputFilename(for: .makeSmaller, inputs: ["Clip.MOV"], hasPicture: false) == "Clip-small.m4a")
    }

    /// A disk takes 255 bytes for a name, and three of them can be one letter.
    @Test func aLongNameLeavesRoomForWhatIsAdded() {
        let long = String(repeating: "長", count: 82) + ".jpg"
        for kind in FileTransformKind.allCases { #expect(FileTransformPlan.outputFilename(for: kind, inputs: [long]).utf8.count <= 240, "\(kind)") }
        #expect(FileTransformPlan.outputFilename(for: .removeBackground, inputs: ["cat.jpg"]) == "cat-cutout.png")
    }

    /// The name of a file somebody sent can hold signs that turn the direction of writing.
    @Test func signsHiddenInANameAreWrittenOut() {
        let work = FileWork(number: 1, kind: .copyText, files: ["/p/invoice\u{202E}gnp.exe"])
        #expect(work.detail == #"invoice\u{202E}gnp.exe"#)
        #expect(!FileTransformPlan.refusal(.copyText, of: ["a\u{202E}b.png"], because: [.failed]).title.unicodeScalars.contains("\u{202E}"))
    }

    @Test func oneOfManyReasonsIsSaid() {
        func title(_ names: [String], _ refusals: [FileTransformRefusal]) -> String { FileTransformPlan.refusal(.removeBackground, of: names, because: refusals).title }
        #expect(title(["sky.jpg"], [.noSubject]) == "No subject in sky.jpg")
        #expect(title(["a.jpg", "b.jpg"], [.noSubject, .failed]) == "Couldn't cut out 2 files")
        #expect(title(["a.jpg", "b.jpg"], [.noSpace, .failed]) == "Not enough space on the disk")
        #expect(FileTransformPlan.refusal(.copyText, of: ["bank.pdf"], because: [.needsPassword]).title == "bank.pdf needs a password")
        #expect(FileTransformPlan.refusal(.copyText, of: ["bank.pdf"], because: [.notAllowed]).title == "bank.pdf is protected")
        #expect(FileTransformPlan.refusal(.fit8MB, of: ["a.mov"], because: [.small]).title == "a.mov fits already")
        #expect(FileTransformPlan.refusal(.makeSmaller, of: ["a.mov", "b.mov"], because: [.small, .small]).title == "2 files are small already")
        #expect(FileTransformPlan.refusal(.fit8MB, of: ["film.mov"], because: [.tooLong]).reason == "Not much of a picture would be left in 8 MB.")
        #expect(FileTransformPlan.shortRefusal(.makeSmaller, because: [.small]) == "Small already")
        #expect(FileTransformPlan.refusal(.copyText, of: ["sky.jpg", "bank.pdf"], because: [.noText, .notAllowed]).title == "1 file is protected")
        #expect(FileTransformPlan.refusal(.copyText, of: ["a.pdf", "b.pdf"], because: [.needsPassword, .needsPassword]).title == "2 files need a password")
        #expect(FileTransformPlan.shortRefusal(.copyText, because: [.noText, .needsPassword]) == "Needs a password")
        #expect(FileTransformPlan.summary("3 cutouts", leaving: [.animated, .noSubject, .failed]) == "3 cutouts, 1 animated skipped, 2 left out")
        #expect(FileTransformPlan.summary("3 cutouts", leaving: []) == "3 cutouts")
    }

    @Test func theTrayAndTheMenuShowWhatFitsTheFiles() {
        #expect(FileTransformPlan.leadingTransforms(for: ["photo.jpg"]) == [.removeBackground, .copyText])
        #expect(FileTransformPlan.leadingTransforms(for: ["scan.pdf"]) == [.copyText])
        #expect(FileTransformPlan.leadingTransforms(for: ["notes.txt"]).isEmpty)
        #expect(FileTransformPlan.trayTransforms(for: ["photo.jpg", "cat.heic"]) == [.removeBackground, .copyText, .optimizeImage, .mergePDF, .compress])
        #expect(FileTransformPlan.trayTransforms(for: ["scan.pdf"]) == [.copyText, .splitPDF, .compress])
        #expect(FileTransformPlan.leadingTransforms(for: ["clip.mov"]) == [.makeSmaller, .makeGIF])
        #expect(FileTransformPlan.trayTransforms(for: ["clip.mov", "b.MP4"]) == [.makeSmaller, .makeGIF, .fit25MB, .fit8MB, .saveSound])
        #expect(FileTransformPlan.trayTransforms(for: ["song.wav"]) == [.makeSmaller, .compress])
        // The Mac does not play this one by itself.
        #expect(FileTransformPlan.trayTransforms(for: ["film.mkv"]) == [.compress])
        #expect(FileTransformPlan.trayTransforms(for: ["old.zip"]) == [.extractArchive])
        #expect(FileTransformPlan.trayTransforms(for: ["Photos", "notes.txt"]) == [.compress])
        // Not known: what the tray offered before it looked at the files.
        #expect(FileTransformPlan.trayTransforms(for: []) == [.optimizeImage, .mergePDF, .compress])
    }
}
