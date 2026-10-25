import Foundation
import Testing
@testable import Lilt

/// Startup calls `removeLeftovers` and quit calls `removeLive`. Each test uses its own defaults
/// suite and a disposable directory, and deletes only those.
@Suite("Partial archive recovery")
struct PartialArchiveRecoveryTests {
    /// A saved path does not identify an inode. The regular file now at that path stays, and so does the record.
    @Test func startupKeepsALegacySentinel() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy").path
            let sentinel = "unrelated-sentinel\n"
            try #require(FileManager.default.createFile(atPath: partial, contents: Data(sentinel.utf8)))
            fixture.seed([partial])

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            ledger.release()
            let saved = fixture.ledger().legacyPaths()
            #expect(saved.contains(partial), "startup recovery forgot a path-only legacy record")
            let contents = try? String(contentsOfFile: partial, encoding: .utf8)
            #expect(contents == sentinel, "startup recovery removed the file at a path-only legacy record")
        }
    }

    @Test func legacySurvivesASecondLaunch() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy").path
            let sentinel = "unrelated-sentinel\n"
            try #require(FileManager.default.createFile(atPath: partial, contents: Data(sentinel.utf8)))
            fixture.seed([partial])

            let first = fixture.ledger()
            first.removeLive()
            #expect(first.legacyPaths() == [partial])
            await first.removeLeftovers()
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            first.release()

            let second = fixture.ledger()
            await second.removeLeftovers()
            let saved = second.legacyPaths()
            #expect(saved == [partial])
            #expect(try String(contentsOfFile: partial, encoding: .utf8) == sentinel)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
        }
    }

    @Test func migrationKeepsEachLegacyPath() async throws {
        try await withFixture { fixture in
            let kept = fixture.directory.appendingPathComponent("kept.txt")
            let link = fixture.directory.appendingPathComponent(".lilt-archive-link")
            let folder = fixture.directory.appendingPathComponent(".lilt-archive-folder")
            let child = folder.appendingPathComponent("inside.txt")
            let missing = fixture.directory.appendingPathComponent(".lilt-archive-gone").path
            let unmounted = "/Volumes/LiltArchiveProof-missing-\(UUID().uuidString)/.lilt-archive-recovery"
            let extra = fixture.directory.appendingPathComponent("extra.txt")
            let keptBytes = Data("kept-sentinel\n".utf8)
            let childBytes = Data("inside-sentinel\n".utf8)
            let extraBytes = Data("extra-sentinel\n".utf8)
            try keptBytes.write(to: kept)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: kept.path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try childBytes.write(to: child)
            try #require(!nodeRemains(missing))
            try #require(!nodeRemains((unmounted as NSString).deletingLastPathComponent))
            let firstWave = [kept.path, link.path, folder.path, missing, unmounted]
            fixture.seed(firstWave)

            let first = fixture.ledger()
            await first.removeLeftovers()
            #expect(first.legacyPaths() == firstWave)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            #expect(try Data(contentsOf: kept) == keptBytes)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == kept.path)
            #expect(try Data(contentsOf: child) == childBytes)
            #expect(!nodeRemains(missing))
            first.release()

            try extraBytes.write(to: extra)
            fixture.seed([kept.path, extra.path])
            let second = fixture.ledger()
            await second.removeLeftovers()
            let union = firstWave + [extra.path]
            #expect(second.legacyPaths() == union)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            #expect(try Data(contentsOf: kept) == keptBytes)
            #expect(try Data(contentsOf: extra) == extraBytes)
            #expect(try Data(contentsOf: child) == childBytes)
            second.release()

            let source = fixture.directory.appendingPathComponent("source.bin")
            let archived = Data("owned-archive-bytes\n".utf8)
            try archived.write(to: source)
            let dest = try fixture.subdirectory("dest")
            let worker = fixture.ledger()
            let job = worker.copy(source, into: dest)
            #expect(job != nil)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            job?.finish()
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            #expect(worker.legacyPaths() == union)
            #expect(worker.ownedJobs().isEmpty)
        }
    }

    @Test func corruptStoreStaysUntouched() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy")
            let sentinel = Data("unrelated-sentinel\n".utf8)
            try sentinel.write(to: partial)
            let object: [String: Any] = [
                "version": 2, "legacy": [partial.path], "jobs": [], "roots": [], "note": "foreign",
            ]
            let blob = try JSONSerialization.data(withJSONObject: object)
            fixture.defaults.set(blob, forKey: PartialArchiveLedger.storageKey)
            fixture.seed([partial.path])

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            #expect(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey) == blob)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(try Data(contentsOf: partial) == sentinel)
            #expect(ledger.legacyPaths() == [partial.path])
            #expect(ledger.ownedJobs().isEmpty)
        }
    }

    @Test func startupRetiresAnOwnedPayload() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let sibling = dest.appendingPathComponent("keep.txt")
            let original = Data("owned-archive-bytes\n".utf8)
            let siblingBytes = Data("sibling-sentinel\n".utf8)
            try original.write(to: source)
            try siblingBytes.write(to: sibling)
            try #require(ownershipIsEnforced(dest))
            let ledger = fixture.ledger()
            var job: OwnedArchiveJob? = ledger.copy(source, into: dest)
            try #require(job != nil)
            let record = try #require(ledger.ownedJobs().first)
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            job = nil
            try #require(try Data(contentsOf: payload) == original)
            ledger.release()

            let next = fixture.ledger()
            await next.removeLeftovers()
            #expect(!nodeRemains(payload.path))
            #expect(next.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sibling) == siblingBytes)
            #expect(try Data(contentsOf: source) == original)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
        }
    }

    @Test func copyFailureLeavesTheSentinel() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let sentinel = dest.appendingPathComponent("keep.txt")
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            try sentinelBytes.write(to: sentinel)
            let folder = try fixture.subdirectory("not-a-file")
            let inside = folder.appendingPathComponent("inside.txt")
            let insideBytes = Data("do-not-copy\n".utf8)
            try insideBytes.write(to: inside)

            let ledger = fixture.ledger()
            #expect(ledger.copy(folder, into: dest) == nil)
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
            #expect(try Data(contentsOf: inside) == insideBytes)
            await ledger.removeLeftovers()
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
        }
    }

    @Test func publishFailureRetiresPayload() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let sentinel = dest.appendingPathComponent("keep.txt")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            let original = Data("owned-archive-bytes\n".utf8)
            try sentinelBytes.write(to: sentinel)
            try original.write(to: source)
            let ledger = fixture.ledger()
            let job = try #require(ledger.copy(source, into: dest))
            let payload = payloadURL(try #require(ledger.ownedJobs().first))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dest.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path) }

            #expect(job.publish(as: "Notes.zip") == .failed)
            #expect(try Data(contentsOf: payload) == original)
            job.finish()
            #expect(!nodeRemains(payload.path))
            #expect(!nodeRemains(dest.appendingPathComponent("Notes.zip").path))
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test func publishSkipsExistingNames() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            let first = Data("first-zip\n".utf8)
            let second = Data("second-zip\n".utf8)
            try original.write(to: source)
            try first.write(to: dest.appendingPathComponent("Notes.zip"))
            try second.write(to: dest.appendingPathComponent("Notes 2.zip"))
            let ledger = fixture.ledger()
            let job = try #require(ledger.copy(source, into: dest))
            #expect(job.publish(as: "Notes.zip") == .placed)
            job.finish()
            #expect(job.publish(as: "Notes.zip") == .failed)

            let placed = dest.appendingPathComponent("Notes 3.zip")
            #expect(try Data(contentsOf: dest.appendingPathComponent("Notes.zip")) == first)
            #expect(try Data(contentsOf: dest.appendingPathComponent("Notes 2.zip")) == second)
            #expect(try Data(contentsOf: placed) == original)
            #expect(ledger.ownedJobs().isEmpty)
            await ledger.removeLeftovers()
            #expect(try Data(contentsOf: placed) == original)
            #expect(ledger.ownedJobs().isEmpty)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
        }
    }

    @Test func publishedZipIsReadable() async throws {
        try await withFixture { fixture in
            let notes = fixture.directory.appendingPathComponent("Notes.txt")
            let body = Data("archive-sentinel\n".utf8)
            let prior = Data("prior-zip\n".utf8)
            try body.write(to: notes)
            try prior.write(to: fixture.directory.appendingPathComponent("Notes.zip"))
            let noteVolume = try notes.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            let folderVolume = try fixture.directory.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            try #require(noteVolume != nil && noteVolume == folderVolume)

            #expect(await FileCompressor.zip([notes]))
            let placed = fixture.directory.appendingPathComponent("Notes 2.zip")
            #expect(try Data(contentsOf: fixture.directory.appendingPathComponent("Notes.zip")) == prior)
            #expect(nodeRemains(placed.path))
            let out = try fixture.subdirectory("out")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", placed.path, out.path]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            #expect(try Data(contentsOf: out.appendingPathComponent("Notes.txt")) == body)
            let zipped = try Data(contentsOf: placed)

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            #expect(try Data(contentsOf: placed) == zipped)
            #expect(try Data(contentsOf: out.appendingPathComponent("Notes.txt")) == body)
            #expect(ledger.ownedJobs().isEmpty)
        }
    }

    @Test func replacedRootIsNotDeleted() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            let ledger = fixture.ledger()
            let job = try #require(ledger.copy(source, into: dest))
            let record = try #require(ledger.ownedJobs().first)
            let root = dest.appendingPathComponent(record.rootName)
            let aside = dest.appendingPathComponent("aside-root")
            try FileManager.default.moveItem(at: root, to: aside)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let decoy = root.appendingPathComponent("decoy.txt")
            let decoyBytes = Data("decoy-sentinel\n".utf8)
            try decoyBytes.write(to: decoy)

            job.finish()
            let movedPayload = aside.appendingPathComponent(record.jobName).appendingPathComponent(record.payloadName)
            #expect(try Data(contentsOf: decoy) == decoyBytes)
            #expect(!nodeRemains(movedPayload.path))
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test func replacedAncestorIsNotDeleted() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let sibling = dest.appendingPathComponent("keep.txt")
            let original = Data("owned-archive-bytes\n".utf8)
            let siblingBytes = Data("keep-sentinel\n".utf8)
            try original.write(to: source)
            try siblingBytes.write(to: sibling)
            let ledger = fixture.ledger()
            let job = try #require(ledger.copy(source, into: dest))
            let record = try #require(ledger.ownedJobs().first)
            let aside = fixture.directory.appendingPathComponent("aside-dest")
            try FileManager.default.moveItem(at: dest, to: aside)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
            let decoy = dest.appendingPathComponent("decoy.txt")
            let decoyBytes = Data("decoy-sentinel\n".utf8)
            try decoyBytes.write(to: decoy)

            job.finish()
            let movedPayload = aside.appendingPathComponent(record.rootName)
                .appendingPathComponent(record.jobName).appendingPathComponent(record.payloadName)
            let movedSibling = aside.appendingPathComponent("keep.txt")
            #expect(try Data(contentsOf: decoy) == decoyBytes)
            #expect(try Data(contentsOf: movedSibling) == siblingBytes)
            #expect(!nodeRemains(movedPayload.path))
            #expect(ledger.ownedJobs().isEmpty)
        }
    }

    @Test func mismatchedPayloadStaysPut() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            let ledger = fixture.ledger()
            var job: OwnedArchiveJob? = ledger.copy(source, into: dest)
            try #require(job != nil)
            let record = try #require(ledger.ownedJobs().first)
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            job = nil
            try FileManager.default.removeItem(at: payload)
            let replacement = Data("mismatch-sentinel\n".utf8)
            try replacement.write(to: payload)
            ledger.release()

            let next = fixture.ledger()
            await next.removeLeftovers()
            #expect(try Data(contentsOf: payload) == replacement)
            #expect(next.ownedJobs() == [record])
            await next.removeLeftovers()
            #expect(try Data(contentsOf: payload) == replacement)
            #expect(next.ownedJobs() == [record])
        }
    }

    @Test func mismatchedRootStaysPut() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            let ledger = fixture.ledger()
            var job: OwnedArchiveJob? = ledger.copy(source, into: dest)
            try #require(job != nil)
            let record = try #require(ledger.ownedJobs().first)
            let root = dest.appendingPathComponent(record.rootName)
            let aside = dest.appendingPathComponent("aside-root")
            job = nil
            try FileManager.default.moveItem(at: root, to: aside)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let decoy = root.appendingPathComponent("decoy.txt")
            let decoyBytes = Data("decoy-sentinel\n".utf8)
            try decoyBytes.write(to: decoy)
            let realPayload = aside.appendingPathComponent(record.jobName).appendingPathComponent(record.payloadName)
            ledger.release()

            let next = fixture.ledger()
            await next.removeLeftovers()
            #expect(try Data(contentsOf: decoy) == decoyBytes)
            #expect(try Data(contentsOf: realPayload) == original)
            #expect(next.ownedJobs() == [record])
            await next.removeLeftovers()
            #expect(next.ownedJobs() == [record])
            #expect(try Data(contentsOf: realPayload) == original)
        }
    }

    @Test func missingNamespaceStaysRecorded() async throws {
        try await withFixture { fixture in
            let sentinel = fixture.directory.appendingPathComponent("keep.txt")
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            try sentinelBytes.write(to: sentinel)
            let parent = "/Volumes/LiltArchiveProof-missing-\(UUID().uuidString)"
            var store = OwnershipStore()
            store.jobs = [OwnedJobRecord(
                volumeUUID: "not-a-volume", rootFileID: 1, jobFileID: 2, payloadFileID: 3,
                nonce: "not-our-nonce", parentPath: parent, rootName: "decoy-root",
                jobName: "decoy-job", payloadName: "payload"
            )]
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            fixture.defaults.set(try encoder.encode(store), forKey: PartialArchiveLedger.storageKey)
            try #require(!nodeRemains(parent))

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            #expect(ledger.ownedJobs().count == 1)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
            #expect(!nodeRemains(parent))
            await ledger.removeLeftovers()
            #expect(ledger.ownedJobs().count == 1)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
        }
    }

    /// `copy` blocks in `open` on a fifo after the job record is saved. Quit must leave that job.
    /// Connecting the writer makes `fcopyfile` fail, and that failure retires only the owned job.
    @Test func quitSkipsABusyCopy() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let sentinel = dest.appendingPathComponent("keep.txt")
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            try sentinelBytes.write(to: sentinel)
            let fifo = fixture.directory.appendingPathComponent("feed.fifo")
            try #require(mkfifo(fifo.path, 0o600) == 0)
            let ledger = fixture.ledger()
            let held = HeldCopy(ledger: ledger, source: fifo, destination: dest)
            defer { held.release() }
            try #require(held.waitUntilRecorded())
            let record = try #require(ledger.ownedJobs().first)
            let jobDir = dest.appendingPathComponent(record.rootName).appendingPathComponent(record.jobName)

            ledger.removeLive()
            #expect(ledger.ownedJobs().map(\.jobFileID) == [record.jobFileID])
            #expect(nodeRemains(jobDir.path))
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
            #expect(ledger.copy(sentinel, into: dest) == nil)
            #expect(ledger.ownedJobs().map(\.jobFileID) == [record.jobFileID])

            #expect(held.release() == nil)
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
        }
    }

    /// A second startup pass waits with the first one and does not retire the job it is copying.
    @Test func recoverySkipsABusyCopy() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let sentinel = dest.appendingPathComponent("keep.txt")
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            try sentinelBytes.write(to: sentinel)
            let fifo = fixture.directory.appendingPathComponent("feed.fifo")
            try #require(mkfifo(fifo.path, 0o600) == 0)
            let ledger = fixture.ledger()
            let held = HeldCopy(ledger: ledger, source: fifo, destination: dest)
            defer { held.release() }
            try #require(held.waitUntilRecorded())
            let record = try #require(ledger.ownedJobs().first)
            let jobDir = dest.appendingPathComponent(record.rootName).appendingPathComponent(record.jobName)

            async let first: Void = ledger.removeLeftovers()
            async let second: Void = ledger.removeLeftovers()
            _ = await (first, second)
            #expect(ledger.ownedJobs().map(\.jobFileID) == [record.jobFileID])
            #expect(nodeRemains(jobDir.path))
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)

            #expect(held.release() == nil)
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
        }
    }

    @Test func quitRefusesAnotherCopy() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let sentinel = dest.appendingPathComponent("keep.txt")
            let original = Data("owned-archive-bytes\n".utf8)
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            try original.write(to: source)
            try sentinelBytes.write(to: sentinel)
            let ledger = fixture.ledger()
            ledger.removeLive()

            #expect(ledger.copy(source, into: dest) == nil)
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: source) == original)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names == ["keep.txt"])
        }
    }

    /// A second manager for the same journal must not recover the job the first one still owns.
    @Test func anotherManagerLeavesALiveCopy() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            let owner = fixture.ledger()
            let job = try #require(owner.copy(source, into: dest))
            let record = try #require(owner.ownedJobs().first)
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            let saved = fixture.defaults.data(forKey: PartialArchiveLedger.storageKey)
            let stranded = "/Volumes/LiltArchiveProof-missing-\(UUID().uuidString)/left-behind"
            fixture.seed([stranded])

            let intruder = fixture.ledger()
            await intruder.removeLeftovers()

            #expect(try Data(contentsOf: payload) == original)
            #expect(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey) == saved)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == [stranded])
            #expect(job.publish(as: "Notes.zip") == .placed)
            #expect(try Data(contentsOf: dest.appendingPathComponent("Notes.zip")) == original)
            #expect(try Data(contentsOf: source) == original)
            job.finish()
            #expect(owner.ownedJobs().isEmpty)
        }
    }

    /// A present non-document must stay byte-for-value, and it authorizes neither migration nor a copy.
    @Test func startupLeavesAWrongTypeJournal() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy")
            let sentinel = Data("unrelated-sentinel\n".utf8)
            try sentinel.write(to: partial)
            let marker = "not-a-document"
            fixture.defaults.set(marker, forKey: PartialArchiveLedger.storageKey)
            fixture.seed([partial.path])

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) as? String == marker)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(try Data(contentsOf: partial) == sentinel)

            let source = fixture.directory.appendingPathComponent("source.bin")
            let archived = Data("owned-archive-bytes\n".utf8)
            try archived.write(to: source)
            let dest = try fixture.subdirectory("dest")
            #expect(ledger.copy(source, into: dest) == nil)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) as? String == marker)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(try Data(contentsOf: partial) == sentinel)
            #expect(try Data(contentsOf: source) == archived)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    /// Empty stored data is present state. It is not an absent journal.
    @Test func startupLeavesAnEmptyJournalDocument() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy")
            let sentinel = Data("unrelated-sentinel\n".utf8)
            try sentinel.write(to: partial)
            fixture.defaults.set(Data(), forKey: PartialArchiveLedger.storageKey)
            fixture.seed([partial.path])

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            #expect(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey) == Data())
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(try Data(contentsOf: partial) == sentinel)

            let source = fixture.directory.appendingPathComponent("source.bin")
            let archived = Data("owned-archive-bytes\n".utf8)
            try archived.write(to: source)
            let dest = try fixture.subdirectory("dest")
            #expect(ledger.copy(source, into: dest) == nil)
            #expect(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey) == Data())
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(try Data(contentsOf: partial) == sentinel)
            #expect(try Data(contentsOf: source) == archived)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    /// A reported write failure stops startup migration and a later copy. The legacy key stays.
    @Test func reportedFlushFailureKeepsTheLegacyKey() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy")
            let sentinel = Data("unrelated-sentinel\n".utf8)
            let archived = Data("owned-archive-bytes\n".utf8)
            try sentinel.write(to: partial)
            let source = fixture.directory.appendingPathComponent("source.bin")
            try archived.write(to: source)
            let dest = try fixture.subdirectory("dest")
            try #require(ownershipIsEnforced(dest))
            let journal = MemoryJournal()
            journal.failWrites = true
            journal.plant([partial.path], forKey: PartialArchiveLedger.legacyKey)
            let lease = fixture.directory.appendingPathComponent("flush.lock")
            let ledger = PartialArchiveLedger(journal: journal, leaseURL: lease)

            await ledger.removeLeftovers()
            #expect(journal.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(journal.data(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(ledger.copy(source, into: dest) == nil)
            #expect(journal.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(journal.data(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: partial) == sentinel)
            #expect(try Data(contentsOf: source) == archived)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)

            journal.failWrites = false
            await ledger.removeLeftovers()
            #expect(journal.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            let saved = journal.data(forKey: PartialArchiveLedger.storageKey)
            #expect(saved != nil)
            let job = try #require(ledger.copy(source, into: dest))
            let record = try #require(ledger.ownedJobs().first)
            #expect(try Data(contentsOf: payloadURL(record)) == archived)
            job.finish()
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: partial) == sentinel)

            journal.failWrites = true
            journal.plant([partial.path], forKey: PartialArchiveLedger.legacyKey)
            let afterFinish = journal.data(forKey: PartialArchiveLedger.storageKey)
            await ledger.removeLeftovers()
            #expect(journal.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(journal.data(forKey: PartialArchiveLedger.storageKey) == afterFinish)
            #expect(afterFinish != saved)
            ledger.release()
        }
    }

    /// Finishing one live copy does not drop the busy protection of another owned job.
    @Test func finishingOneLiveCopyKeepsTheOther() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let sentinel = dest.appendingPathComponent("keep.txt")
            let sentinelBytes = Data("keep-sentinel\n".utf8)
            try sentinelBytes.write(to: sentinel)
            let firstFIFO = fixture.directory.appendingPathComponent("one.fifo")
            let secondFIFO = fixture.directory.appendingPathComponent("two.fifo")
            try #require(mkfifo(firstFIFO.path, 0o600) == 0)
            try #require(mkfifo(secondFIFO.path, 0o600) == 0)
            let ledger = fixture.ledger()
            let first = HeldCopy(ledger: ledger, source: firstFIFO, destination: dest)
            defer { first.release() }
            try #require(first.waitUntilCount(1))
            let second = HeldCopy(ledger: ledger, source: secondFIFO, destination: dest)
            defer { second.release() }
            try #require(second.waitUntilCount(2))

            let records = ledger.ownedJobs()
            try #require(records.count == 2)
            #expect(Set(records.map(\.jobFileID)).count == 2)
            #expect(Set(records.map(\.nonce)).count == 2)
            ledger.removeLive()
            #expect(ledger.ownedJobs().count == 2)

            #expect(first.release() == nil)
            let left = ledger.ownedJobs()
            let kept = try #require(left.first)
            #expect(left.count == 1)
            let keptDir = dest.appendingPathComponent(kept.rootName).appendingPathComponent(kept.jobName)
            #expect(nodeRemains(keptDir.path))
            let removed = try #require(records.first { $0.nonce != kept.nonce })
            let removedDir = dest.appendingPathComponent(removed.rootName).appendingPathComponent(removed.jobName)
            #expect(!nodeRemains(removedDir.path))
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)

            #expect(second.release() == nil)
            #expect(ledger.ownedJobs().isEmpty)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
        }
    }

    /// An extended ACL on the owned job withdraws retirement authority. The payload stays.
    @Test func anExtendedACLStopsRetirement() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let sibling = dest.appendingPathComponent("keep.txt")
            let original = Data("owned-archive-bytes\n".utf8)
            let siblingBytes = Data("sibling-sentinel\n".utf8)
            try original.write(to: source)
            try siblingBytes.write(to: sibling)
            try #require(ownershipIsEnforced(dest))
            let ledger = fixture.ledger()
            var job: OwnedArchiveJob? = ledger.copy(source, into: dest)
            try #require(job != nil)
            let record = try #require(ledger.ownedJobs().first)
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            job = nil
            ledger.release()

            let chmod = Process()
            chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
            chmod.arguments = ["+a", "user:\(NSUserName()) allow read", payload.deletingLastPathComponent().path]
            try chmod.run()
            chmod.waitUntilExit()
            try #require(chmod.terminationStatus == 0)

            let next = fixture.ledger()
            await next.removeLeftovers()
            #expect(try Data(contentsOf: payload) == original)
            #expect(next.ownedJobs() == [record])
            #expect(try Data(contentsOf: sibling) == siblingBytes)
            #expect(try Data(contentsOf: source) == original)
        }
    }

    /// An ordinary new lease file allows a real copy. A manager that always refuses cannot pass.
    @Test func freshLeaseCopiesIntoTheDestination() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let lease = fixture.directory.appendingPathComponent("fresh.lock")
            #expect(!nodeRemains(lease.path))

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            let job = try #require(ledger.copy(source, into: dest))
            let record = try #require(ledger.ownedJobs().first)
            #expect(try Data(contentsOf: payloadURL(record)) == original)
            #expect(try Data(contentsOf: source) == original)
            var info = stat()
            #expect(lstat(lease.path, &info) == 0)
            #expect(info.st_mode & S_IFMT == S_IFREG)
            _ = job
        }
    }

    /// A second manager for an ordinary lock file already held must not copy or retire the live payload.
    @Test func heldOrdinaryLeaseRefusesTheNextCopy() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let owner = fixture.ledger()
            let job = try #require(owner.copy(source, into: dest))
            let record = try #require(owner.ownedJobs().first)
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            var leaseInfo = stat()
            try #require(lstat(fixture.leaseURL.path, &leaseInfo) == 0)
            try #require(leaseInfo.st_mode & S_IFMT == S_IFREG)

            let intruder = fixture.ledger()
            await intruder.removeLeftovers()
            #expect(try Data(contentsOf: payload) == original)
            #expect(intruder.copy(source, into: dest) == nil)
            #expect(owner.ownedJobs() == [record])
            var after = stat()
            #expect(lstat(fixture.leaseURL.path, &after) == 0)
            #expect(after.st_mode & S_IFMT == S_IFREG)
            #expect(after.st_ino == leaseInfo.st_ino)
            _ = job
        }
    }

    /// A symlink lease must not be followed into its target. Startup and copy stay refused.
    @Test func symlinkLeaseLeavesTheSentinel() async throws {
        try await withFixture { fixture in
            let sentinel = fixture.directory.appendingPathComponent("lease-sentinel")
            let bytes = Data("lease-sentinel\n".utf8)
            try bytes.write(to: sentinel)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: sentinel.path)
            let lease = fixture.directory.appendingPathComponent("lease.lock")
            try FileManager.default.createSymbolicLink(atPath: lease.path, withDestinationPath: sentinel.path)
            try #require(try FileManager.default.destinationOfSymbolicLink(atPath: lease.path) == sentinel.path)
            try #require(permissionBits(sentinel.path) == 0o640)
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)
            try #require(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(try Data(contentsOf: sentinel) == bytes)
            #expect(permissionBits(sentinel.path) == 0o640)
            var linkInfo = stat()
            #expect(lstat(lease.path, &linkInfo) == 0)
            #expect(linkInfo.st_mode & S_IFMT == S_IFLNK)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: lease.path) == sentinel.path)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    /// A hard-linked lease name is the sentinel inode. Claiming it must not change that inode.
    @Test func hardLinkedLeaseLeavesTheSentinel() async throws {
        try await withFixture { fixture in
            let sentinel = fixture.directory.appendingPathComponent("lease-sentinel")
            let bytes = Data("lease-sentinel\n".utf8)
            try bytes.write(to: sentinel)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: sentinel.path)
            let lease = fixture.directory.appendingPathComponent("lease.lock")
            try #require(link(sentinel.path, lease.path) == 0)
            var before = stat()
            try #require(lstat(sentinel.path, &before) == 0)
            try #require(before.st_nlink == 2)
            try #require(permissionBits(sentinel.path) == 0o640)
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)
            try #require(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(try Data(contentsOf: sentinel) == bytes)
            #expect(permissionBits(sentinel.path) == 0o640)
            #expect(permissionBits(lease.path) == 0o640)
            var left = stat()
            var right = stat()
            #expect(lstat(sentinel.path, &left) == 0)
            #expect(lstat(lease.path, &right) == 0)
            #expect(left.st_ino == right.st_ino)
            #expect(left.st_nlink == 2)
            #expect(right.st_mode & S_IFMT == S_IFREG)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    /// A fifo lease is the wrong type. Opening it must not change it, and copy stays refused.
    @Test func fifoLeaseIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let lease = fixture.directory.appendingPathComponent("lease.fifo")
            try #require(mkfifo(lease.path, 0o640) == 0)
            try #require(chmod(lease.path, 0o640) == 0)
            try #require(permissionBits(lease.path) == 0o640)
            var before = stat()
            try #require(lstat(lease.path, &before) == 0)
            try #require(before.st_mode & S_IFMT == S_IFIFO)
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)
            try #require(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            var after = stat()
            #expect(lstat(lease.path, &after) == 0)
            #expect(after.st_mode & S_IFMT == S_IFIFO)
            #expect(after.st_ino == before.st_ino)
            #expect(permissionBits(lease.path) == 0o640)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    /// A directory at the lease path is the wrong type. Rejecting it must leave the directory in place.
    @Test func directoryLeaseIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let lease = try fixture.subdirectory("lease-entry")
            try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: lease.path)
            try #require(permissionBits(lease.path) == 0o750)
            var before = stat()
            try #require(lstat(lease.path, &before) == 0)
            try #require(before.st_mode & S_IFMT == S_IFDIR)
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)
            try #require(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            var after = stat()
            #expect(lstat(lease.path, &after) == 0)
            #expect(after.st_mode & S_IFMT == S_IFDIR)
            #expect(after.st_ino == before.st_ino)
            #expect(permissionBits(lease.path) == 0o750)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }
}

private struct RecoveryFixture {
    let suite: String
    let defaults: UserDefaults
    let directory: URL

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
        defaults.set(paths, forKey: PartialArchiveLedger.legacyKey)
    }

    var leaseURL: URL { directory.appendingPathComponent("ledger.lock") }

    func ledger() -> PartialArchiveLedger {
        PartialArchiveLedger(defaults: defaults, leaseURL: leaseURL)
    }

    func subdirectory(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private func withFixture(_ body: (RecoveryFixture) async throws -> Void) async throws {
    let fixture = try RecoveryFixture.make()
    defer { fixture.close() }
    try await body(fixture)
}

private func ownershipIsEnforced(_ url: URL) -> Bool {
    let fd = open(url.path, O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var info = statfs()
    guard fstatfs(fd, &info) == 0 else { return false }
    return info.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0
}

private final class MemoryJournal: ArchiveJournal {
    private var values: [String: Any] = [:]
    var failWrites = false

    func plant(_ value: Any?, forKey key: String) {
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
    }

    func object(forKey key: String) -> Any? { values[key] }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }

    func write(_ data: Data, forKey key: String) -> Bool {
        if failWrites { return false }
        values[key] = data
        return true
    }

    func remove(forKey key: String) -> Bool {
        if failWrites { return false }
        values.removeValue(forKey: key)
        return true
    }
}

private func nodeRemains(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

private func permissionBits(_ path: String) -> mode_t? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return info.st_mode & mode_t(0o777)
}

private func payloadURL(_ record: OwnedJobRecord) -> URL {
    URL(fileURLWithPath: record.parentPath, isDirectory: true)
        .appendingPathComponent(record.rootName, isDirectory: true)
        .appendingPathComponent(record.jobName, isDirectory: true)
        .appendingPathComponent(record.payloadName)
}

/// Holds `copy` inside `open` of a fifo. The job record is already on disk. `release` connects a
/// writer so `open` returns; `fcopyfile` then fails and the copy retires its own job.
private final class HeldCopy: @unchecked Sendable {
    private let gate = CopyGate()
    private let ledger: PartialArchiveLedger
    private let source: URL
    private let lock = NSLock()
    private var released = false
    private var result: OwnedArchiveJob??

    init(ledger: PartialArchiveLedger, source: URL, destination: URL) {
        self.ledger = ledger
        self.source = source
        let gate = self.gate
        Thread.detachNewThread {
            gate.finish(ledger.copy(source, into: destination))
        }
    }

    func waitUntilRecorded() -> Bool {
        waitUntilCount(1)
    }

    func waitUntilCount(_ count: Int) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if ledger.ownedJobs().count >= count { return true }
            if gate.isFinished() { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return ledger.ownedJobs().count >= count
    }

    @discardableResult
    func release() -> OwnedArchiveJob? {
        lock.lock()
        if let result { lock.unlock(); return result }
        if released {
            lock.unlock()
            while true {
                lock.lock()
                if let result { lock.unlock(); return result }
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        released = true
        lock.unlock()
        let bytes = Array("fifo-sentinel\n".utf8)
        while !gate.isFinished() {
            let writer = open(source.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
            if writer >= 0 {
                bytes.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { _ = write(writer, base, raw.count) }
                }
                close(writer)
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let job = gate.take()
        lock.lock()
        result = .some(job)
        lock.unlock()
        return job
    }

    deinit { release() }
}

private final class CopyGate: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var job: OwnedArchiveJob?
    private var finished = false

    func finish(_ job: OwnedArchiveJob?) {
        lock.lock()
        self.job = job
        finished = true
        lock.unlock()
        done.signal()
    }

    func isFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func take() -> OwnedArchiveJob? {
        done.wait()
        lock.lock()
        defer { lock.unlock() }
        return job
    }
}
