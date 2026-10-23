import Foundation
import Testing
@testable import Lilt

/// `AppDelegate.applicationDidFinishLaunching` calls `removeLeftovers`, and
/// `applicationWillTerminate` calls `removeLive`. These tests use those two methods on a ledger
/// whose defaults suite is thrown away with the test. They do not read or write the user's
/// `partialArchives` array.
@Suite("Partial archive recovery")
struct PartialArchiveRecoveryTests {
    fileprivate static let key = "partialArchives"
    /// Long enough for the utility-queue `lstat` scheduled by `removeLeftovers` to finish.
    /// A record that is still present at the end of this window was kept. One that disappears
    /// during the window was dropped.
    fileprivate static let recoveryWindow: TimeInterval = 1

    @Test func unmountedVolumeStaysAcrossLaunches() throws {
        try withFixture { fixture in
            let partial = unmountedPartialPath()
            let volume = (partial as NSString).deletingLastPathComponent
            try #require(!FileManager.default.fileExists(atPath: volume))
            try #require(!FileManager.default.fileExists(atPath: partial))
            let keep = fixture.directory.appendingPathComponent("keep.txt").path
            try #require(FileManager.default.createFile(atPath: keep, contents: Data("keep\n".utf8)))
            fixture.seed([partial, keep])

            fixture.ledger().removeLeftovers()
            #expect(fixture.saved.contains(partial), "startup recovery dropped \(partial) before cleanup ran")
            let saved = fixture.pathsWhileRetained([partial])
            #expect(saved.contains(partial), "startup recovery dropped \(partial) while \(volume) was not mounted")
            #expect(!saved.contains(keep))
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")

            let relaunch = fixture.ledger()
            relaunch.removeLeftovers()
            #expect(fixture.saved.contains(partial), "a second launch did not still have \(partial)")
            let retried = fixture.pathsWhileRetained([partial])
            #expect(retried.contains(partial), "a second launch did not keep \(partial) while \(volume) was still not mounted")
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")
        }
    }

    @Test func quitLeavesAnUnmountedVolumeRetryable() throws {
        try withFixture { fixture in
            let partial = unmountedPartialPath()
            let volume = (partial as NSString).deletingLastPathComponent
            try #require(!FileManager.default.fileExists(atPath: volume))
            let keep = fixture.directory.appendingPathComponent("keep.txt").path
            try #require(FileManager.default.createFile(atPath: keep, contents: Data("keep\n".utf8)))
            let ledger = fixture.ledger()
            ledger.record(partial)
            ledger.record(keep)
            try #require(fixture.saved.contains(partial))

            ledger.removeLive()
            #expect(fixture.saved.contains(partial), "quit recovery dropped \(partial) while \(volume) was not mounted")
            #expect(!fixture.saved.contains(keep))
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")

            fixture.ledger().removeLeftovers()
            let retried = fixture.pathsWhileRetained([partial])
            #expect(retried.contains(partial), "the next launch could not retry \(partial)")
        }
    }

    @Test func startupRecoveryRemovesAMountedPartial() throws {
        try withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-mounted").path
            let keep = fixture.directory.appendingPathComponent("keep.txt").path
            try #require(FileManager.default.createFile(atPath: partial, contents: Data("incomplete\n".utf8)))
            try #require(FileManager.default.createFile(atPath: keep, contents: Data("keep\n".utf8)))
            fixture.seed([partial])

            fixture.ledger().removeLeftovers()
            #expect(fixture.becomesTrue { !nodeRemains(partial) })
            #expect(fixture.becomesTrue { fixture.saved.isEmpty })
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")
        }
    }

    /// A saved path does not identify an inode. The regular file now at that path stays, and so does the record.
    @Test func startupKeepsALegacySentinel() throws {
        try withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy").path
            let sentinel = "unrelated-sentinel\n"
            try #require(FileManager.default.createFile(atPath: partial, contents: Data(sentinel.utf8)))
            fixture.seed([partial])

            fixture.ledger().removeLeftovers()
            let saved = fixture.pathsWhileRetained([partial], requireFullWindow: true)
            #expect(saved.contains(partial), "startup recovery forgot a path-only legacy record")
            let contents = try? String(contentsOfFile: partial, encoding: .utf8)
            #expect(contents == sentinel, "startup recovery removed the file at a path-only legacy record")
        }
    }

    /// The parent directory exists and the partial does not. That is also a custom mount whose
    /// leftover directory is still on disk while the volume is gone. The record stays.
    @Test func missingPartialStaysAcrossLaunches() throws {
        try withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-gone").path
            let keep = fixture.directory.appendingPathComponent("keep.txt").path
            try #require(!nodeRemains(partial))
            try #require(nodeRemains(fixture.directory.path))
            try #require(FileManager.default.createFile(atPath: keep, contents: Data("keep\n".utf8)))
            fixture.seed([partial, keep])

            fixture.ledger().removeLeftovers()
            #expect(fixture.saved.contains(partial), "startup recovery dropped a missing partial")
            let saved = fixture.pathsWhileRetained([partial])
            #expect(saved.contains(partial))
            #expect(!saved.contains(keep))
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")

            fixture.ledger().removeLeftovers()
            let retried = fixture.pathsWhileRetained([partial])
            #expect(retried.contains(partial), "a second launch dropped a missing partial")
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")
        }
    }

    @Test func quitKeepsAMissingPartial() throws {
        try withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-gone").path
            let keep = fixture.directory.appendingPathComponent("keep.txt").path
            try #require(!nodeRemains(partial))
            try #require(nodeRemains(fixture.directory.path))
            try #require(FileManager.default.createFile(atPath: keep, contents: Data("keep\n".utf8)))
            let ledger = fixture.ledger()
            ledger.record(partial)
            ledger.record(keep)
            try #require(fixture.saved.contains(partial))

            ledger.removeLive()
            #expect(fixture.saved.contains(partial), "quit recovery dropped a missing partial")
            #expect(!fixture.saved.contains(keep))
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")

            fixture.ledger().removeLeftovers()
            let retried = fixture.pathsWhileRetained([partial])
            #expect(retried.contains(partial), "the next launch dropped a missing partial")
        }
    }

    @Test func startupLeavesThisRunsPartial() throws {
        try withFixture { fixture in
            let live = fixture.directory.appendingPathComponent(".lilt-archive-live").path
            let keep = fixture.directory.appendingPathComponent("keep.txt").path
            try #require(FileManager.default.createFile(atPath: live, contents: Data("writing\n".utf8)))
            try #require(FileManager.default.createFile(atPath: keep, contents: Data("keep\n".utf8)))
            let ledger = fixture.ledger()
            ledger.record(live)

            ledger.removeLeftovers()
            let saved = fixture.pathsWhileRetained([live])
            #expect(saved == [live])
            #expect(nodeRemains(live))
            #expect(try String(contentsOfFile: live, encoding: .utf8) == "writing\n")
            #expect(try String(contentsOfFile: keep, encoding: .utf8) == "keep\n")
        }
    }

    @Test func keepsSymlinkAndDirectory() throws {
        try withFixture { fixture in
            let target = fixture.directory.appendingPathComponent("keep.txt").path
            let link = fixture.directory.appendingPathComponent(".lilt-archive-link").path
            let folder = fixture.directory.appendingPathComponent(".lilt-archive-folder")
            let child = folder.appendingPathComponent("inside.txt").path
            try #require(FileManager.default.createFile(atPath: target, contents: Data("keep\n".utf8)))
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #require(FileManager.default.createFile(atPath: child, contents: Data("inside\n".utf8)))
            fixture.seed([link, folder.path])

            fixture.ledger().removeLeftovers()
            #expect(fixture.saved.contains(link))
            #expect(fixture.saved.contains(folder.path))
            let saved = fixture.pathsWhileRetained([link, folder.path], requireFullWindow: true)
            #expect(nodeRemains(link))
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == target)
            #expect(nodeRemains(folder.path))
            #expect(try String(contentsOfFile: child, encoding: .utf8) == "inside\n")
            #expect(try String(contentsOfFile: target, encoding: .utf8) == "keep\n")
            #expect(saved.contains(link), "startup recovery dropped the symlink record without unlinking it")
            #expect(saved.contains(folder.path), "startup recovery dropped the directory record without removing it")
        }
    }

}

private struct RecoveryFixture {
    let suite: String
    let defaults: UserDefaults
    let directory: URL

    var saved: [String] { defaults.stringArray(forKey: PartialArchiveRecoveryTests.key) ?? [] }

    static func make() throws -> RecoveryFixture {
        let suite = "dev.lilt.partial-archive-recovery.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            struct SuiteUnavailable: Error {}
            throw SuiteUnavailable()
        }
        defaults.removePersistentDomain(forName: suite)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lilt-partial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return RecoveryFixture(suite: suite, defaults: defaults, directory: directory)
    }

    func close() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    func seed(_ paths: [String]) {
        defaults.set(paths, forKey: PartialArchiveRecoveryTests.key)
    }

    func ledger() -> PartialArchiveLedger {
        PartialArchiveLedger(defaults: defaults)
    }

    /// Saved paths, returned early if any of `paths` leaves the ledger. When every path stays,
    /// waits out the recovery window so a late clear is visible. `requireFullWindow` also waits
    /// the window out when a path is already gone, which gives the queued unlink time to run.
    func pathsWhileRetained(_ paths: [String], requireFullWindow: Bool = false) -> [String] {
        let deadline = Date().addingTimeInterval(PartialArchiveRecoveryTests.recoveryWindow)
        var saved = self.saved
        if !requireFullWindow && paths.contains(where: { !saved.contains($0) }) { return saved }
        while Date() < deadline {
            if !requireFullWindow && paths.contains(where: { !saved.contains($0) }) { return saved }
            Thread.sleep(forTimeInterval: 0.02)
            saved = self.saved
        }
        return saved
    }

    func becomesTrue(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(PartialArchiveRecoveryTests.recoveryWindow)
        if predicate() { return true }
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
            if predicate() { return true }
        }
        return predicate()
    }
}

private func withFixture(_ body: (RecoveryFixture) throws -> Void) throws {
    let fixture = try RecoveryFixture.make()
    defer { fixture.close() }
    try body(fixture)
}

private func unmountedPartialPath() -> String {
    "/Volumes/LiltArchiveProof-missing-\(UUID().uuidString)/.lilt-archive-recovery"
}

private func nodeRemains(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}
