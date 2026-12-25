import Foundation
import Testing
@testable import Lilt

/// What the archive ledger reads from directories, and the ones it makes and takes away again.
@Suite("Archive directories")
struct ArchiveDirectoryTests {
    @Test func entryNamesOfEveryLengthAreRead() throws {
        try withDirectory { directory in
            var names = Set((1...255).map { String(repeating: "a", count: $0) })
            // APFS counts characters, so 255 of these are 765 bytes, the longest entry there is.
            for length in [1, 85, 86, 254, 255] {
                names.insert(String(repeating: "é", count: length))
                names.insert(String(repeating: "界", count: length))
            }
            for name in names {
                let fd = open(directory.path + "/" + name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
                try #require(fd >= 0, "\(name)")
                close(fd)
            }
            let stream = try #require(opendir(directory.path))
            defer { closedir(stream) }
            var read: [String] = []
            while let entry = readdir(stream) { read.append(PartialArchiveLedger.entryName(entry)) }
            #expect(read.count == names.count + 2)
            #expect(Set(read) == names.union([".", ".."]))
        }
    }

    /// The ledger asks twice about one open directory: before it removes the payload, and before
    /// it removes the directory itself.
    @Test func everyLookAtADirectoryStartsOver() throws {
        try withDirectory { directory in
            let fd = open(directory.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            try #require(fd >= 0)
            defer { close(fd) }
            #expect(PartialArchiveLedger.directoryIsEmpty(fd))
            let file = directory.appendingPathComponent("someone-elses.txt")
            try Data("keep\n".utf8).write(to: file)
            for look in 1...3 { #expect(!PartialArchiveLedger.directoryIsEmpty(fd), "look \(look)") }
            try FileManager.default.removeItem(at: file)
            #expect(PartialArchiveLedger.directoryIsEmpty(fd))
        }
    }

    @Test func aDirectoryThatCannotBeReadIsNotCalledEmpty() throws {
        try withDirectory { directory in
            let fd = open(directory.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            try #require(fd >= 0)
            defer { close(fd) }
            try #require(fchmod(fd, 0) == 0)
            #expect(!PartialArchiveLedger.directoryIsEmpty(fd))
        }
    }

    @Test func aCopyTakesItsStagingDirectoryAway() throws {
        try withCopy { copy in
            let job = try #require(copy.run())
            let staging = try #require(copy.journal.staging)
            #expect(!exists(staging))
            #expect(job.publish(as: "out.zip") == .placed)
            job.finish()
            #expect(try Data(contentsOf: copy.destination.appendingPathComponent("out.zip")) == copy.bytes)
        }
    }

    @Test func aCopyThatFailsTakesItsStagingDirectoryAway() throws {
        try withCopy { copy in
            copy.journal.acceptsRoot = false
            #expect(copy.run() == nil)
            let staging = try #require(copy.journal.staging)
            #expect(!exists(staging))
        }
    }

    /// macOS removes a directory that holds nothing but `._` files, and those files with it.
    @Test(arguments: ["someone-elses.txt", "._someone-elses.txt"])
    func aStagingDirectoryWithAFileInItStays(name: String) throws {
        try withCopy { copy in
            let kept = Data("keep\n".utf8)
            copy.journal.whileStaged = { staging in try kept.write(to: staging.appendingPathComponent(name)) }
            let job = try #require(copy.run())
            let staging = try #require(copy.journal.staging)
            defer { try? FileManager.default.removeItem(at: staging) }
            #expect(try Data(contentsOf: staging.appendingPathComponent(name)) == kept)
            job.finish()
        }
    }

    @Test func aDirectoryPutInTheStagingDirectorysPlaceStays() throws {
        try withCopy { copy in
            let aside = copy.destination.appendingPathComponent("aside")
            copy.journal.whileStaged = { staging in
                try FileManager.default.moveItem(at: staging, to: aside)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            }
            let job = try #require(copy.run())
            let staging = try #require(copy.journal.staging)
            defer { try? FileManager.default.removeItem(at: staging) }
            #expect(exists(staging))
            #expect(exists(aside))
            job.finish()
        }
    }
}

private func exists(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
}

private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("lilt-archive-directory-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer {
        chmod(directory.path, 0o700)
        try? FileManager.default.removeItem(at: directory)
    }
    try body(directory)
}

private struct StagedCopy {
    let journal: StagingJournal
    let ledger: PartialArchiveLedger
    let source: URL
    let destination: URL
    let bytes: Data

    func run() -> OwnedArchiveJob? { ledger.copy(source, into: destination) }
}

private func withCopy(_ body: (StagedCopy) throws -> Void) throws {
    try withDirectory { directory in
        let bytes = Data("archive bytes\n".utf8)
        let source = directory.appendingPathComponent("source.zip")
        try bytes.write(to: source)
        let destination = directory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let journal = StagingJournal()
        let ledger = PartialArchiveLedger(journal: journal, leaseURL: directory.appendingPathComponent("lease.lock"))
        try body(StagedCopy(journal: journal, ledger: ledger, source: source, destination: destination, bytes: bytes))
        if let failure = journal.failure { throw failure }
    }
}

/// The ledger records a new root while the root is still in the staging directory, and moves it out
/// after that. So the write that records one is the moment to find that directory or change it.
private final class StagingJournal: ArchiveJournal {
    var acceptsRoot = true
    var whileStaged: (URL) throws -> Void = { _ in }
    private(set) var staging: URL?
    private(set) var failure: (any Error)?
    private var values: [String: Data] = [:]

    func object(forKey key: String) -> Any? { values[key] }
    func data(forKey key: String) -> Data? { values[key] }
    func stringArray(forKey key: String) -> [String]? { nil }

    func write(_ data: Data, forKey key: String) -> Bool {
        if staging == nil || !acceptsRoot, let root = (try? JSONDecoder().decode(OwnershipStore.self, from: data))?.roots.last {
            guard let staging = Self.directory(holding: root) else { return false }
            self.staging = staging
            do { try whileStaged(staging) } catch { failure = error }
            guard acceptsRoot else { return false }
        }
        values[key] = data
        return true
    }

    func remove(forKey key: String) -> Bool {
        values[key] = nil
        return true
    }

    /// macOS opens a file by volume and file number under `/.vol`, and reports the path it has now.
    private static func directory(holding root: OwnedRootRecord) -> URL? {
        var parent = stat()
        guard lstat(root.parentPath, &parent) == 0 else { return nil }
        let fd = open("/.vol/\(parent.st_dev)/\(root.fileID)", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0 else { return nil }
        return URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent()
    }
}
