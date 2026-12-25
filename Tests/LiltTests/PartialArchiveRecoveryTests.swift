import Foundation
import Testing
@testable import Lilt

@Suite("Partial archive recovery")
struct PartialArchiveRecoveryTests {
    @Test func startupKeepsALegacySentinel() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy").path
            let sentinel = "unrelated-sentinel\n"
            try #require(FileManager.default.createFile(atPath: partial, contents: Data(sentinel.utf8)))
            fixture.seed([partial])

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            try #require(ledger.legacyPaths().contains(partial))
            let stored = try #require(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey))
            let decoded = try JSONDecoder().decode(OwnershipStore.self, from: stored)
            try #require(decoded.version == 2)
            try #require(decoded.legacy.contains(partial))
            try #require(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            try #require(try String(contentsOfFile: partial, encoding: .utf8) == sentinel)
        }
    }

    @Test func legacySurvivesASecondLaunch() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy").path
            let sentinel = "unrelated-sentinel\n"
            try #require(FileManager.default.createFile(atPath: partial, contents: Data(sentinel.utf8)))
            fixture.seed([partial])

            let prior = PriorManager()
            func firstPass() async {
                let first = fixture.ledger()
                prior.observe(first, lease: fixture.leaseURL)
                first.removeLive()
                #expect(first.legacyPaths() == [partial])
                await first.removeLeftovers()
                #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            }
            await firstPass()
            try await requireRetired(prior)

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

            let priorFirst = PriorManager()
            func migratedFirst() async throws {
                let first = fixture.ledger()
                priorFirst.observe(first, lease: fixture.leaseURL)
                await first.removeLeftovers()
                #expect(first.legacyPaths() == firstWave)
                #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
                #expect(try Data(contentsOf: kept) == keptBytes)
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == kept.path)
                #expect(try Data(contentsOf: child) == childBytes)
                #expect(!nodeRemains(missing))
            }
            try await migratedFirst()
            try await requireRetired(priorFirst)

            try extraBytes.write(to: extra)
            fixture.seed([kept.path, extra.path])
            let union = firstWave + [extra.path]
            let priorSecond = PriorManager()
            func migratedSecond() async throws {
                let second = fixture.ledger()
                priorSecond.observe(second, lease: fixture.leaseURL)
                await second.removeLeftovers()
                #expect(second.legacyPaths() == union)
                #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
                #expect(try Data(contentsOf: kept) == keptBytes)
                #expect(try Data(contentsOf: extra) == extraBytes)
                #expect(try Data(contentsOf: child) == childBytes)
            }
            try await migratedSecond()
            try await requireRetired(priorSecond)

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
            let prior = PriorManager()
            let record = try #require(abandonedRecord(in: fixture, source: source, destination: dest, prior: prior))
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            try await requireRetired(prior)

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
            let prior = PriorManager()
            let record = try #require(abandonedRecord(in: fixture, source: source, destination: dest, prior: prior))
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            try FileManager.default.removeItem(at: payload)
            let replacement = Data("mismatch-sentinel\n".utf8)
            try replacement.write(to: payload)
            try await requireRetired(prior)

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
            let prior = PriorManager()
            let record = try #require(abandonedRecord(in: fixture, source: source, destination: dest, prior: prior))
            let root = dest.appendingPathComponent(record.rootName)
            let aside = dest.appendingPathComponent("aside-root")
            try FileManager.default.moveItem(at: root, to: aside)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let decoy = root.appendingPathComponent("decoy.txt")
            let decoyBytes = Data("decoy-sentinel\n".utf8)
            try decoyBytes.write(to: decoy)
            let realPayload = aside.appendingPathComponent(record.jobName).appendingPathComponent(record.payloadName)
            try await requireRetired(prior)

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
        }
    }

    @Test func rejectedPayloadIDWriteRetiresPayloadAndRecord() async throws {
        try await withFixture { fixture in
            let probe = try rejectPayloadCopy(in: fixture, andFollowingWrites: false)
            let payload = payloadURL(probe.record)
            let jobDirectory = payload.deletingLastPathComponent()
            let payloadCount = (try? Data(contentsOf: payload))?.count
            let payloadMode = permissionBits(payload.path)
            let jobMode = permissionBits(jobDirectory.path)
            #expect(probe.record.payloadFileID != nil)
            #expect(probe.record.parentPath == probe.sibling.deletingLastPathComponent().path)
            #expect(payloadCount == nil)
            #expect(payloadMode == nil)
            #expect(jobMode == nil)
            let stored = try #require(probe.journal.data(forKey: PartialArchiveLedger.storageKey))
            let decoded = try JSONDecoder().decode(OwnershipStore.self, from: stored)
            let retainedPayloadIDs = decoded.jobs
                .filter { $0.jobFileID == probe.record.jobFileID }
                .map(\.payloadFileID)
            #expect(retainedPayloadIDs.isEmpty)
            #expect(try Data(contentsOf: probe.sibling) == probe.siblingBytes)
            #expect(try Data(contentsOf: probe.source) == probe.sourceBytes)

            try await requireRetired(probe.prior)
            let next = PartialArchiveLedger(journal: probe.journal, leaseURL: probe.lease)
            await next.removeLeftovers()
            #expect(try Data(contentsOf: probe.sibling) == probe.siblingBytes)
            #expect(try Data(contentsOf: probe.source) == probe.sourceBytes)
        }
    }

    @Test func rejectedPayloadIDAndFollowingWritesKeepNilIDEvidence() async throws {
        try await withFixture { fixture in
            let probe = try rejectPayloadCopy(in: fixture, andFollowingWrites: true)
            let payload = payloadURL(probe.record)
            let jobDirectory = payload.deletingLastPathComponent()
            let payloadCount = (try? Data(contentsOf: payload))?.count
            let payloadMode = permissionBits(payload.path)
            let jobMode = permissionBits(jobDirectory.path)
            #expect(probe.record.payloadFileID != nil)
            #expect(probe.record.parentPath == probe.sibling.deletingLastPathComponent().path)
            #expect(payloadCount == nil)
            #expect(payloadMode == nil)
            #expect(jobMode == nil)
            let stored = try #require(probe.journal.data(forKey: PartialArchiveLedger.storageKey))
            #expect(stored == probe.nilPayloadIDStore)
            let decoded = try JSONDecoder().decode(OwnershipStore.self, from: stored)
            let retained = try #require(decoded.jobs.first { $0.jobFileID == probe.record.jobFileID })
            #expect(retained.payloadFileID == nil)
            #expect(retained.nonce == probe.record.nonce)
            #expect(try Data(contentsOf: probe.sibling) == probe.siblingBytes)
            #expect(try Data(contentsOf: probe.source) == probe.sourceBytes)

            try await requireRetired(probe.prior)
            let next = PartialArchiveLedger(journal: probe.journal, leaseURL: probe.lease)
            await next.removeLeftovers()
            #expect(try Data(contentsOf: probe.sibling) == probe.siblingBytes)
            #expect(try Data(contentsOf: probe.source) == probe.sourceBytes)
            let afterRecovery = try #require(probe.journal.data(forKey: PartialArchiveLedger.storageKey))
            #expect(afterRecovery == probe.nilPayloadIDStore)
        }
    }

    @Test func failedLegacyRemovalKeepsThePathUntilRetry() async throws {
        try await withFixture { fixture in
            let partial = fixture.directory.appendingPathComponent(".lilt-archive-legacy")
            let sentinel = Data("unrelated-sentinel\n".utf8)
            try sentinel.write(to: partial)
            let journal = MemoryJournal()
            journal.failRemoves = true
            journal.plant([partial.path], forKey: PartialArchiveLedger.legacyKey)
            let lease = fixture.directory.appendingPathComponent("remove.lock")
            let prior = PriorManager()
            func failedRemoval() async {
                let ledger = PartialArchiveLedger(journal: journal, leaseURL: lease)
                prior.observe(ledger, lease: lease)
                await ledger.removeLeftovers()
                ledger.removeLive()
            }
            await failedRemoval()

            let stored = try #require(journal.data(forKey: PartialArchiveLedger.storageKey))
            let decoded = try JSONDecoder().decode(OwnershipStore.self, from: stored)
            #expect(decoded.version == 2)
            #expect(decoded.legacy == [partial.path])
            #expect(journal.stringArray(forKey: PartialArchiveLedger.legacyKey) == [partial.path])
            #expect(try Data(contentsOf: partial) == sentinel)

            journal.failRemoves = false
            try await requireRetired(prior)
            let next = PartialArchiveLedger(journal: journal, leaseURL: lease)
            await next.removeLeftovers()
            next.removeLive()
            let retry = try #require(journal.data(forKey: PartialArchiveLedger.storageKey))
            let decodedRetry = try JSONDecoder().decode(OwnershipStore.self, from: retry)
            #expect(retry == stored)
            #expect(decodedRetry.legacy == [partial.path])
            #expect(journal.stringArray(forKey: PartialArchiveLedger.legacyKey) == nil)
            #expect(try Data(contentsOf: partial) == sentinel)
        }
    }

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
            let prior = PriorManager()
            let record = try #require(abandonedRecord(in: fixture, source: source, destination: dest, prior: prior))
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)

            let chmod = Process()
            chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
            chmod.arguments = ["+a", "user:\(NSUserName()) allow read", payload.deletingLastPathComponent().path]
            try chmod.run()
            chmod.waitUntilExit()
            try #require(chmod.terminationStatus == 0)
            try await requireRetired(prior)

            let next = fixture.ledger()
            await next.removeLeftovers()
            #expect(try Data(contentsOf: payload) == original)
            #expect(next.ownedJobs() == [record])
            #expect(try Data(contentsOf: sibling) == siblingBytes)
            #expect(try Data(contentsOf: source) == original)
        }
    }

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

    @Test func existingPrivateLeaseIsReacquired() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))

            let prior = PriorManager()
            func claimed() -> ino_t? {
                let ledger = fixture.ledger()
                prior.observe(ledger, lease: fixture.leaseURL)
                guard let job = ledger.copy(source, into: dest) else { return nil }
                job.finish()
                var info = stat()
                guard lstat(fixture.leaseURL.path, &info) == 0 else { return nil }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
                guard permissionBits(fixture.leaseURL.path) == 0o600 else { return nil }
                return info.st_ino
            }
            let inode = try #require(claimed())
            try await requireRetired(prior)

            let next = fixture.ledger()
            let job = try #require(next.copy(source, into: dest))
            let record = try #require(next.ownedJobs().first)
            #expect(try Data(contentsOf: payloadURL(record)) == original)
            var after = stat()
            #expect(lstat(fixture.leaseURL.path, &after) == 0)
            #expect(after.st_ino == inode)
            #expect(after.st_nlink == 1)
            #expect(after.st_mode & S_IFMT == S_IFREG)
            #expect(permissionBits(fixture.leaseURL.path) == 0o600)
            job.finish()
            #expect(next.ownedJobs().isEmpty)
            #expect(nodeRemains(fixture.leaseURL.path))
        }
    }

    @Test func retainedJobKeepsTheLease() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let held = try #require(retainedJob(in: fixture, source: source, destination: dest))
            let payload = payloadURL(held.record)
            try #require(try Data(contentsOf: payload) == original)
            let saved = fixture.defaults.data(forKey: PartialArchiveLedger.storageKey)

            let intruder = fixture.ledger()
            await intruder.removeLeftovers()
            #expect(intruder.copy(source, into: dest) == nil)
            #expect(try Data(contentsOf: payload) == original)
            #expect(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey) == saved)
            #expect(held.job.publish(as: "Notes.zip") == .placed)
            #expect(try Data(contentsOf: dest.appendingPathComponent("Notes.zip")) == original)
            #expect(try Data(contentsOf: source) == original)
            held.job.finish()
        }
    }

    @Test func recoveryKeepsTheLease() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let sibling = dest.appendingPathComponent("keep.txt")
            let original = Data("owned-archive-bytes\n".utf8)
            let siblingBytes = Data("sibling-sentinel\n".utf8)
            try original.write(to: source)
            try siblingBytes.write(to: sibling)
            try #require(ownershipIsEnforced(dest))
            let abandoned = PriorManager()
            let record = try #require(abandonedRecord(in: fixture, source: source, destination: dest, prior: abandoned))
            let payload = payloadURL(record)
            try #require(try Data(contentsOf: payload) == original)
            try await requireRetired(abandoned)
            let saved = try #require(fixture.defaults.data(forKey: PartialArchiveLedger.storageKey))

            let journal = MemoryJournal()
            journal.plant(saved, forKey: PartialArchiveLedger.storageKey)
            let lease = fixture.directory.appendingPathComponent("recover.lock")
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            journal.armBarrier(entered: entered, release: release)
            let recovery = PriorManager()
            func blocked() async throws -> PriorManager {
                let task = startBlockedRecovery(journal: journal, lease: lease, prior: recovery)
                let started = waitForSignal(entered, seconds: 5)
                if started {
                    let intruder = PartialArchiveLedger(journal: journal, leaseURL: lease)
                    await intruder.removeLeftovers()
                    #expect(intruder.copy(source, into: dest) == nil)
                    #expect(journal.data(forKey: PartialArchiveLedger.storageKey) == saved)
                    #expect(try Data(contentsOf: sibling) == siblingBytes)
                }
                #expect(started)
                release.signal()
                await task.value
                return recovery
            }
            let prior = try await blocked()
            try await requireRetired(prior)

            let next = PartialArchiveLedger(journal: journal, leaseURL: lease)
            #expect(next.ownedJobs().isEmpty)
            #expect(!nodeRemains(payload.path))
            #expect(try Data(contentsOf: sibling) == siblingBytes)
            #expect(try Data(contentsOf: source) == original)
            let resumed = try #require(next.copy(source, into: dest))
            resumed.finish()
            #expect(next.ownedJobs().isEmpty)
            #expect(nodeRemains(lease.path))
        }
    }

    @Test func concurrentFirstCreatorClaimsOnce() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let journal = MemoryJournal()
            let lease = fixture.directory.appendingPathComponent("race.lock")
            #expect(!nodeRemains(lease.path))
            let ready = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let box = JobBox()
            for _ in 0..<2 {
                Thread.detachNewThread {
                    ready.wait()
                    let ledger = PartialArchiveLedger(journal: journal, leaseURL: lease)
                    box.add(ledger.copy(source, into: dest))
                    done.signal()
                }
            }
            ready.signal()
            ready.signal()
            #expect(waitForSignal(done, seconds: 10))
            #expect(waitForSignal(done, seconds: 10))
            let jobs = box.snapshot()
            #expect(jobs.count == 2)
            #expect(jobs.compactMap { $0 }.count == 1)
            var info = stat()
            #expect(lstat(lease.path, &info) == 0)
            #expect(info.st_mode & S_IFMT == S_IFREG)
            #expect(info.st_nlink == 1)
            #expect(permissionBits(lease.path) == 0o600)
            let winner = try #require(jobs.compactMap { $0 }.first)
            #expect(winner.publish(as: "Notes.zip") == .placed)
            #expect(try Data(contentsOf: dest.appendingPathComponent("Notes.zip")) == original)
            winner.finish()
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.contains("Notes.zip"))
            #expect(names.filter { $0.hasPrefix(".lilt-r-") }.count == 1)
        }
    }

    @Test func permissiveLeaseIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let lease = fixture.leaseURL
            let bytes = Data("lease-sentinel\n".utf8)
            try bytes.write(to: lease)
            try #require(chmod(lease.path, 0o640) == 0)
            try #require(permissionBits(lease.path) == 0o640)
            let held = open(lease.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            try #require(held >= 0)
            defer { close(held) }
            try #require(flock(held, LOCK_EX) == 0)
            var before = stat()
            try #require(lstat(lease.path, &before) == 0)
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(try Data(contentsOf: lease) == bytes)
            #expect(permissionBits(lease.path) == 0o640)
            var after = stat()
            #expect(lstat(lease.path, &after) == 0)
            #expect(after.st_ino == before.st_ino)
            #expect(after.st_nlink == 1)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func aclLeaseIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let lease = fixture.leaseURL
            let bytes = Data("lease-sentinel\n".utf8)
            try bytes.write(to: lease)
            try #require(chmod(lease.path, 0o600) == 0)
            try #require(runChmod(["+a", "user:\(NSUserName()) allow read", lease.path]) == 0)
            try #require(extendedACLPresent(lease.path) == true)
            var before = stat()
            try #require(lstat(lease.path, &before) == 0)
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = fixture.ledger()
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(try Data(contentsOf: lease) == bytes)
            #expect(permissionBits(lease.path) == 0o600)
            #expect(extendedACLPresent(lease.path) == true)
            var after = stat()
            #expect(lstat(lease.path, &after) == 0)
            #expect(after.st_ino == before.st_ino)
            #expect(after.st_nlink == 1)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func openParentIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let parent = try fixture.subdirectory("open-parent")
            try #require(chmod(parent.path, 0o777) == 0)
            let marker = parent.appendingPathComponent("keep.txt")
            let markerBytes = Data("keep-sentinel\n".utf8)
            try markerBytes.write(to: marker)
            let lease = parent.appendingPathComponent("lease.lock")
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(!nodeRemains(lease.path))
            #expect(permissionBits(parent.path) == 0o777)
            #expect(try Data(contentsOf: marker) == markerBytes)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func aclParentIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let parent = try fixture.subdirectory("acl-parent")
            try #require(chmod(parent.path, 0o700) == 0)
            try #require(runChmod(["+a", "user:\(NSUserName()) allow read", parent.path]) == 0)
            try #require(extendedACLPresent(parent.path) == true)
            let lease = parent.appendingPathComponent("lease.lock")
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(!nodeRemains(lease.path))
            #expect(permissionBits(parent.path) == 0o700)
            #expect(extendedACLPresent(parent.path) == true)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func replaceableAncestorIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let outer = fixture.directory.appendingPathComponent("world")
            let inner = outer.appendingPathComponent("private-parent")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try #require(chmod(inner.path, 0o700) == 0)
            try #require(chmod(outer.path, 0o777) == 0)
            let outerMode = try #require(statusMode(outer.path))
            #expect((outerMode & S_ISVTX) == 0)
            let marker = inner.appendingPathComponent("keep.txt")
            let markerBytes = Data("keep-sentinel\n".utf8)
            try markerBytes.write(to: marker)
            let lease = inner.appendingPathComponent("lease.lock")
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(!nodeRemains(lease.path))
            #expect(permissionBits(outer.path) == 0o777)
            #expect((try #require(statusMode(outer.path)) & S_ISVTX) == 0)
            #expect(permissionBits(inner.path) == 0o700)
            #expect(try Data(contentsOf: marker) == markerBytes)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func stickyAncestorAllowsTheLease() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let outer = fixture.directory.appendingPathComponent("sticky-world")
            let inner = outer.appendingPathComponent("private-parent")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try #require(chmod(inner.path, 0o700) == 0)
            try #require(chmod(outer.path, 0o1777) == 0)
            let outerMode = try #require(statusMode(outer.path))
            try #require((outerMode & S_ISVTX) != 0)
            let lease = inner.appendingPathComponent("lease.lock")

            func claimed() -> Bool {
                let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
                guard let job = ledger.copy(source, into: dest) else { return false }
                job.finish()
                return ledger.ownedJobs().isEmpty
            }
            #expect(claimed())
            #expect(permissionBits(lease.path) == 0o600)
            var info = stat()
            #expect(lstat(lease.path, &info) == 0)
            #expect(info.st_mode & S_IFMT == S_IFREG)
            #expect(info.st_nlink == 1)
            #expect(permissionBits(inner.path) == 0o700)
            #expect(permissionBits(outer.path) == 0o777)
            #expect((try #require(statusMode(outer.path)) & S_ISVTX) != 0)
        }
    }

    @Test func symlinkParentIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let real = try fixture.subdirectory("real-parent")
            let marker = real.appendingPathComponent("keep.txt")
            let markerBytes = Data("keep-sentinel\n".utf8)
            try markerBytes.write(to: marker)
            let link = fixture.directory.appendingPathComponent("link-parent")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let lease = link.appendingPathComponent("lease.lock")
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
            #expect(!nodeRemains(real.appendingPathComponent("lease.lock").path))
            #expect(!nodeRemains(lease.path))
            #expect(try Data(contentsOf: marker) == markerBytes)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func missingAppDirectoryIsCreatedPrivate() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let anchor = try fixture.subdirectory("support")
            try #require(chmod(anchor.path, 0o700) == 0)
            let app = anchor.appendingPathComponent("dev.lilt.Lilt")
            #expect(!nodeRemains(app.path))
            let lease = app.appendingPathComponent("partial-archive.lock")

            func claimed() -> Bool {
                let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
                guard let job = ledger.copy(source, into: dest) else { return false }
                job.finish()
                return ledger.ownedJobs().isEmpty
            }
            #expect(claimed())
            #expect(permissionBits(anchor.path) == 0o700)
            #expect(permissionBits(app.path) == 0o700)
            #expect(extendedACLPresent(app.path) == false)
            #expect(permissionBits(lease.path) == 0o600)
            #expect(extendedACLPresent(lease.path) == false)
            var info = stat()
            #expect(lstat(lease.path, &info) == 0)
            #expect(info.st_mode & S_IFMT == S_IFREG)
            #expect(info.st_nlink == 1)
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test func denyDeleteAncestorStillClaims() async throws {
        try await withFixture { fixture in
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            let anchor = try fixture.subdirectory("support-like")
            try #require(chmod(anchor.path, 0o700) == 0)
            defer { _ = runChmod(["-N", anchor.path]) }
            try #require(runChmod(["+a", "group:everyone deny delete", anchor.path]) == 0)
            try #require(extendedACLPresent(anchor.path) == true)
            let app = anchor.appendingPathComponent("AppDir")
            let lease = app.appendingPathComponent("partial-archive.lock")

            func claimed() -> Bool {
                let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
                guard let job = ledger.copy(source, into: dest) else { return false }
                job.finish()
                return ledger.ownedJobs().isEmpty
            }
            #expect(claimed())
            #expect(permissionBits(anchor.path) == 0o700)
            #expect(extendedACLPresent(anchor.path) == true)
            #expect(permissionBits(app.path) == 0o700)
            #expect(extendedACLPresent(app.path) == false)
            #expect(permissionBits(lease.path) == 0o600)
            #expect(extendedACLPresent(lease.path) == false)
            var info = stat()
            #expect(lstat(lease.path, &info) == 0)
            #expect(info.st_nlink == 1)
            #expect(info.st_mode & S_IFMT == S_IFREG)
        }
    }

    @Test func grantingAncestorIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let outer = fixture.directory.appendingPathComponent("grant-ancestor")
            let inner = outer.appendingPathComponent("private-parent")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try #require(chmod(outer.path, 0o755) == 0)
            try #require(chmod(inner.path, 0o700) == 0)
            defer { _ = runChmod(["-N", outer.path]) }
            try #require(runChmod(["+a", "group:everyone allow delete_child", outer.path]) == 0)
            try #require(extendedACLText(outer.path) == deleteChildAncestorACL)
            try #require(extendedACLText(inner.path) == "")
            let outerMode = try #require(statusMode(outer.path))
            try #require((outerMode & 0o022) == 0)
            try #require((outerMode & S_ISVTX) == 0)
            let marker = inner.appendingPathComponent("keep.txt")
            let markerBytes = Data("keep-sentinel\n".utf8)
            try markerBytes.write(to: marker)
            let lease = inner.appendingPathComponent("lease.lock")
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(!nodeRemains(lease.path))
            #expect(permissionBits(outer.path) == 0o755)
            #expect(permissionBits(inner.path) == 0o700)
            #expect((try #require(statusMode(outer.path)) & S_ISVTX) == 0)
            #expect(extendedACLText(outer.path) == deleteChildAncestorACL)
            #expect(extendedACLText(inner.path) == "")
            #expect(try Data(contentsOf: marker) == markerBytes)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }

    @Test func grantingGrandparentIsLeftUntouched() async throws {
        try await withFixture { fixture in
            let anchor = try fixture.subdirectory("grant-support")
            try #require(chmod(anchor.path, 0o755) == 0)
            defer { _ = runChmod(["-N", anchor.path]) }
            try #require(runChmod(["+a", "group:everyone allow delete_child", anchor.path]) == 0)
            try #require(extendedACLText(anchor.path) == deleteChildAncestorACL)
            let anchorMode = try #require(statusMode(anchor.path))
            try #require((anchorMode & 0o022) == 0)
            let marker = anchor.appendingPathComponent("keep.txt")
            let markerBytes = Data("keep-sentinel\n".utf8)
            try markerBytes.write(to: marker)
            let app = anchor.appendingPathComponent("AppDir")
            #expect(!nodeRemains(app.path))
            let lease = app.appendingPathComponent("partial-archive.lock")
            let legacy = [fixture.directory.appendingPathComponent("legacy-record").path]
            fixture.seed(legacy)

            let ledger = PartialArchiveLedger(defaults: fixture.defaults, leaseURL: lease)
            await ledger.removeLeftovers()
            let dest = try fixture.subdirectory("dest")
            let source = fixture.directory.appendingPathComponent("source.bin")
            let original = Data("owned-archive-bytes\n".utf8)
            try original.write(to: source)
            try #require(ownershipIsEnforced(dest))
            #expect(ledger.copy(source, into: dest) == nil)

            #expect(!nodeRemains(app.path))
            #expect(!nodeRemains(lease.path))
            #expect(permissionBits(anchor.path) == 0o755)
            #expect(extendedACLText(anchor.path) == deleteChildAncestorACL)
            #expect(try Data(contentsOf: marker) == markerBytes)
            #expect(fixture.defaults.stringArray(forKey: PartialArchiveLedger.legacyKey) == legacy)
            #expect(fixture.defaults.object(forKey: PartialArchiveLedger.storageKey) == nil)
            #expect(try Data(contentsOf: source) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            #expect(names.isEmpty)
        }
    }
}

/// Preferences kept in memory. A real suite for each test leaves a file in ~/Library/Preferences
/// and an open folder in macOS's preferences service, and a few hundred of those stop every app
/// on the Mac from saving its settings.
private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func synchronize() -> Bool { true }
}

private struct RecoveryFixture {
    let defaults: UserDefaults
    let directory: URL

    static func make() throws -> RecoveryFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lilt-partial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return RecoveryFixture(defaults: MemoryDefaults(), directory: directory)
    }

    func close() {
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

private final class WriteBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (entered: DispatchSemaphore, release: DispatchSemaphore)?

    func arm(entered: DispatchSemaphore, release: DispatchSemaphore) {
        lock.lock()
        pending = (entered, release)
        lock.unlock()
    }

    func waitIfNeeded() {
        lock.lock()
        let pending = self.pending
        self.pending = nil
        lock.unlock()
        guard let pending else { return }
        pending.entered.signal()
        pending.release.wait()
    }
}

private final class MemoryJournal: ArchiveJournal, @unchecked Sendable {
    private enum PayloadIDFault {
        case allow
        case rejectOnce
        case rejectOnceAndFollowing
    }

    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var barrier: WriteBarrier?
    private var payloadIDFault: PayloadIDFault = .allow
    private var didRejectPayloadID = false
    private var rejectLaterWrites = false
    private var rejectedRecord: OwnedJobRecord?
    private var preservedNilPayloadIDStore: Data?
    private var writesFail = false
    private var removesFail = false

    var failWrites: Bool {
        get { lock.withLock { writesFail } }
        set { lock.withLock { writesFail = newValue } }
    }

    var failRemoves: Bool {
        get { lock.withLock { removesFail } }
        set { lock.withLock { removesFail = newValue } }
    }

    func rejectPayloadIDWrite(andFollowing: Bool) {
        lock.lock()
        payloadIDFault = andFollowing ? .rejectOnceAndFollowing : .rejectOnce
        didRejectPayloadID = false
        rejectLaterWrites = false
        rejectedRecord = nil
        preservedNilPayloadIDStore = nil
        lock.unlock()
    }

    func rejectedPayloadRecord() -> OwnedJobRecord? {
        lock.lock()
        defer { lock.unlock() }
        return rejectedRecord
    }

    func nilPayloadIDStore() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return preservedNilPayloadIDStore
    }

    func armBarrier(entered: DispatchSemaphore, release: DispatchSemaphore) {
        let barrier = WriteBarrier()
        barrier.arm(entered: entered, release: release)
        lock.lock()
        self.barrier = barrier
        lock.unlock()
    }

    func plant(_ value: Any?, forKey key: String) {
        lock.lock()
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
        lock.unlock()
    }

    func object(forKey key: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key] as? Data
    }

    func stringArray(forKey key: String) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        return values[key] as? [String]
    }

    func write(_ data: Data, forKey key: String) -> Bool {
        if failWrites { return false }
        lock.lock()
        if rejectLaterWrites {
            lock.unlock()
            return false
        }
        if payloadIDFault != .allow && !didRejectPayloadID, let record = nonNilPayloadRecord(in: data) {
            didRejectPayloadID = true
            rejectedRecord = record
            preservedNilPayloadIDStore = values[key] as? Data
            if payloadIDFault == .rejectOnceAndFollowing {
                rejectLaterWrites = true
            }
            lock.unlock()
            return false
        }
        let barrier = self.barrier
        lock.unlock()
        barrier?.waitIfNeeded()
        lock.lock()
        values[key] = data
        lock.unlock()
        return true
    }

    func remove(forKey key: String) -> Bool {
        if failWrites || failRemoves { return false }
        lock.lock()
        values.removeValue(forKey: key)
        lock.unlock()
        return true
    }

    private func nonNilPayloadRecord(in data: Data) -> OwnedJobRecord? {
        guard let store = try? JSONDecoder().decode(OwnershipStore.self, from: data) else { return nil }
        return store.jobs.first { $0.payloadFileID != nil }
    }
}

private final class JobBox: @unchecked Sendable {
    private let lock = NSLock()
    private var jobs: [OwnedArchiveJob?] = []

    func add(_ job: OwnedArchiveJob?) {
        lock.lock()
        jobs.append(job)
        lock.unlock()
    }

    func snapshot() -> [OwnedArchiveJob?] {
        lock.lock()
        defer { lock.unlock() }
        return jobs
    }
}

private final class PriorManager {
    private weak var ledger: PartialArchiveLedger?
    private var lease: URL?

    func observe(_ ledger: PartialArchiveLedger, lease: URL) {
        self.ledger = ledger
        self.lease = lease
    }

    /// A weak reference empties before `deinit` closes the lease, so the lease must be free too.
    var isRetired: Bool {
        guard ledger == nil else { return false }
        guard let lease else { return true }
        let fd = open(lease.path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) == 0
    }
}

private func requireRetired(_ prior: PriorManager) async throws {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
        await Task.yield()
        if prior.isRetired { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(prior.isRetired, "prior manager was still alive; retirement was not observed")
}

private struct PayloadRejectionProbe {
    let journal: MemoryJournal
    let prior: PriorManager
    let lease: URL
    let record: OwnedJobRecord
    let nilPayloadIDStore: Data
    let source: URL
    let sibling: URL
    let sourceBytes: Data
    let siblingBytes: Data
}

private func rejectPayloadCopy(
    in fixture: RecoveryFixture, andFollowingWrites: Bool
) throws -> PayloadRejectionProbe {
    let destination = try fixture.subdirectory("dest")
    let source = fixture.directory.appendingPathComponent("source.bin")
    let sibling = destination.appendingPathComponent("keep.txt")
    let sourceBytes = Data("owned-archive-bytes\n".utf8)
    let siblingBytes = Data("keep-sentinel\n".utf8)
    try sourceBytes.write(to: source)
    try siblingBytes.write(to: sibling)
    try #require(ownershipIsEnforced(destination))
    let journal = MemoryJournal()
    journal.rejectPayloadIDWrite(andFollowing: andFollowingWrites)
    let lease = fixture.directory.appendingPathComponent("payload.lock")
    let prior = PriorManager()
    func attempt() -> OwnedArchiveJob? {
        let ledger = PartialArchiveLedger(journal: journal, leaseURL: lease)
        prior.observe(ledger, lease: lease)
        return ledger.copy(source, into: destination)
    }
    try #require(attempt() == nil)
    let record = try #require(journal.rejectedPayloadRecord())
    let nilPayloadIDStore = try #require(journal.nilPayloadIDStore())
    return PayloadRejectionProbe(
        journal: journal, prior: prior, lease: lease, record: record,
        nilPayloadIDStore: nilPayloadIDStore, source: source, sibling: sibling,
        sourceBytes: sourceBytes, siblingBytes: siblingBytes)
}

private func abandonedRecord(
    in fixture: RecoveryFixture, source: URL, destination: URL, prior: PriorManager
) -> OwnedJobRecord? {
    let ledger = fixture.ledger()
    prior.observe(ledger, lease: fixture.leaseURL)
    guard ledger.copy(source, into: destination) != nil else { return nil }
    return ledger.ownedJobs().first
}

private func retainedJob(
    in fixture: RecoveryFixture, source: URL, destination: URL
) -> (job: OwnedArchiveJob, record: OwnedJobRecord)? {
    let ledger = fixture.ledger()
    guard let job = ledger.copy(source, into: destination) else { return nil }
    guard let record = ledger.ownedJobs().first else { return nil }
    return (job, record)
}

private func waitForSignal(_ semaphore: DispatchSemaphore, seconds: Double) -> Bool {
    semaphore.wait(timeout: .now() + seconds) == .success
}

private func startBlockedRecovery(
    journal: MemoryJournal, lease: URL, prior: PriorManager
) -> Task<Void, Never> {
    let ledger = PartialArchiveLedger(journal: journal, leaseURL: lease)
    prior.observe(ledger, lease: lease)
    return Task { await ledger.removeLeftovers() }
}

@discardableResult
private func runChmod(_ arguments: [String]) -> Int32 {
    let chmod = Process()
    chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
    chmod.arguments = arguments
    do {
        try chmod.run()
    } catch {
        return -1
    }
    chmod.waitUntilExit()
    return chmod.terminationStatus
}

/// Darwin `acl_to_text` for `group:everyone allow delete_child` with no inherit words.
/// Flag 12 is the text form chmod stores for this entry. An empty read is absence. Nil is unknown.
private let deleteChildAncestorACL =
    "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow:delete_child\n"

private func extendedACLText(_ path: String) -> String? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    errno = 0
    guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
        return errno == ENOENT ? "" : nil
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    var length = ssize_t(0)
    guard let text = acl_to_text(acl, &length) else { return nil }
    defer { acl_free(UnsafeMutableRawPointer(text)) }
    return String(cString: text)
}

private func extendedACLPresent(_ path: String) -> Bool? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    errno = 0
    guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
        return errno == ENOENT ? false : nil
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    var entry: acl_entry_t?
    errno = 0
    return acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == 0 ? true : nil
}

private func statusMode(_ path: String) -> mode_t? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return info.st_mode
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
        while !gate.isFinished() {
            let writer = open(source.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
            if writer >= 0 {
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
