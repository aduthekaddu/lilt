import AppKit
import Darwin
import Foundation
import Testing
@testable import Lilt
import LiltCore

/// File work stuck on a slow disk stays contained. Swift runs every task in the app on one thread
/// per core, so a file call that blocks there takes that thread from all of them.
@Suite("Files on a slow disk", .serialized)
struct FileWorkTests {
    private static let cores = ProcessInfo.processInfo.activeProcessorCount

    /// A named pipe with no writer stands in for the slow disk: `ditto` blocks opening it.
    @Test func compressesStuckOnASlowDiskLeaveOtherTasksRunning() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-slow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pipe = folder.appendingPathComponent("stuck")
        try #require(mkfifo(pipe.path, 0o600) == 0)

        let finished = DispatchGroup()
        for _ in 0..<Self.cores {
            finished.enter()
            Task.detached(priority: .userInitiated) {
                _ = await FileCompressor.zip([pipe])
                finished.leave()
            }
        }
        // Off Swift's threads, so that the check still runs when they are all taken.
        let (stuck, answered, ended) = await onAThread {
            let stuck = wait(10) { Self.children() >= Self.cores }
            let answered = anotherTaskRuns(.userInitiated)
            // A writer that comes and goes lets every reader finish.
            let ended = wait(10) {
                let writer = open(pipe.path, O_WRONLY | O_NONBLOCK)
                if writer >= 0 { close(writer) }
                return finished.wait(timeout: .now() + 0.01) == .success
            }
            return (stuck, answered, ended)
        }
        #expect(stuck)
        #expect(answered)
        #expect(ended)
    }

    @Test func iconsStuckOnASlowDiskLeaveOtherTasksRunning() async {
        let disk = SlowDisk()
        let icons = await FileIconCache(read: disk.read)
        let tiles = (0..<2 * Self.cores).map { index in Task { await icons.icon(for: "/slow/\(index)") } }
        let (stuck, answered) = await onAThread {
            (wait(10) { disk.reading >= ShelfLedger.maximumChecksInFlight }, anotherTaskRuns(.utility))
        }
        #expect(stuck)
        #expect(answered)
        #expect(disk.mostAtOnce == ShelfLedger.maximumChecksInFlight)
        disk.recover()
        for tile in tiles { #expect(await tile.value != nil) }
    }

    @Test func iconsStuckOnOneDiskDoNotHoldUpAnother() async {
        let disk = SlowDisk()
        let slowRead = disk.read
        let icons = await FileIconCache(read: { $0.hasPrefix("/Volumes/Slow/") ? slowRead($0) : (NSImage(size: NSSize(width: 1, height: 1)), true) })
        let tiles = (0..<20).map { index in Task { await icons.icon(for: "/Volumes/Slow/\(index)") } }
        #expect(await onAThread { wait(10) { disk.reading >= ShelfLedger.maximumChecksInFlight } })
        for path in ["/Users/someone/a.txt", "/Volumes/Backup/a.txt"] {
            let read = DispatchSemaphore(value: 0)
            Task { if await icons.icon(for: path) != nil { read.signal() } }
            #expect(await onAThread { read.wait(timeout: .now() + 2) == .success }, "\(path)")
        }
        #expect(disk.mostAtOnce == ShelfLedger.maximumChecksInFlight)
        disk.recover()
        for tile in tiles { #expect(await tile.value != nil) }
    }

    /// Closing the shelf must not leave reads behind for tiles that are gone, nor hand a tile that
    /// now shows another file the old file's icon.
    @Test func aTileThatGoesAwayGetsNoIconAndStartsNoRead() async {
        let disk = SlowDisk()
        let icons = await FileIconCache(read: disk.read)
        let tiles = (0..<20).map { index in Task { await icons.icon(for: "/slow/\(index)") } }
        #expect(await onAThread { wait(10) { disk.reading >= ShelfLedger.maximumChecksInFlight } })
        tiles.forEach { $0.cancel() }
        disk.recover()
        for tile in tiles { #expect(await tile.value == nil) }
        #expect(disk.started == ShelfLedger.maximumChecksInFlight)
    }

    @Test @MainActor func aFilesIconIsKeptButAMissingFilesIsNot() async {
        let icons = FileIconCache()
        let there = await icons.icon(for: "/bin/ls")
        #expect(there != nil && icons.cached("/bin/ls") === there)
        #expect(await icons.icon(for: "/bin/not-there") != nil)
        #expect(icons.cached("/bin/not-there") == nil)
    }

    /// Files come and go for as long as Lilt runs. Their icons do not all stay.
    @Test @MainActor func iconsAreKeptForOneFullShelf() async {
        let icons = FileIconCache { _ in (NSImage(size: NSSize(width: 1, height: 1)), true) }
        let paths = (0..<3 * ShelfContent.maximumItems).map { "/file/\($0)" }
        for path in paths { _ = await icons.icon(for: path) }
        #expect(paths.filter { icons.cached($0) != nil }.count <= ShelfContent.maximumItems)
        #expect(icons.cached(paths.last!) != nil)
    }

    /// The `ditto`s this process has started and not yet reaped.
    private static func children() -> Int {
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, Int(count))).filter { pid in
            var name = [CChar](repeating: 0, count: 64)
            return proc_name(pid, &name, UInt32(name.count)) > 0 && String(cString: name) == "ditto"
        }.count
    }
}

/// Runs a blocking check on a thread of its own, not on one of Swift's.
private func onAThread<T: Sendable>(_ check: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: check()) }
    }
}

/// Whether Swift still has a thread for a new task of this priority.
private func anotherTaskRuns(_ priority: TaskPriority) -> Bool {
    let ran = DispatchSemaphore(value: 0)
    Task.detached(priority: priority) { ran.signal() }
    return ran.wait(timeout: .now() + 2) == .success
}

private func wait(_ seconds: TimeInterval, until ready: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !ready() {
        if Date() > deadline { return false }
        usleep(5_000)
    }
    return true
}

/// A disk whose reads do not return until it recovers.
private final class SlowDisk: @unchecked Sendable {
    private let condition = NSCondition()
    private var recovered = false
    private var counts = (reading: 0, most: 0, started: 0)

    var reading: Int { condition.withLock { counts.reading } }
    var mostAtOnce: Int { condition.withLock { counts.most } }
    var started: Int { condition.withLock { counts.started } }

    var read: @Sendable (String) -> (icon: NSImage, exists: Bool) {
        { [self] _ in
            condition.withLock {
                counts.reading += 1
                counts.started += 1
                counts.most = max(counts.most, counts.reading)
                while !recovered { condition.wait() }
                counts.reading -= 1
            }
            return (NSImage(size: NSSize(width: 1, height: 1)), true)
        }
    }

    func recover() {
        condition.withLock {
            recovered = true
            condition.broadcast()
        }
    }
}
