import Foundation

/// What a transform, which runs off the main thread, shares with whoever asked for it: how far it is, and whether it
/// should go on.
final class FileWorkControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var cancel: (() -> Void)?
    private var percent = -1
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.onProgress = onProgress
    }

    var isStopped: Bool { lock.withLock { stopped } }

    /// Never waits for the work, which may be stuck on a disk that does not answer.
    func stop() {
        let cancel = lock.withLock {
            stopped = true
            defer { self.cancel = nil }
            return self.cancel
        }
        cancel?()
    }

    /// Does one long step, such as one that another process does. `cancel` ends it early when the work is stopped
    /// meanwhile, or was before.
    @discardableResult
    func step<T>(cancel: @escaping () -> Void, _ body: () -> T) -> T {
        let wasStopped = lock.withLock {
            if !stopped { self.cancel = cancel }
            return stopped
        }
        if wasStopped { cancel() }
        defer { lock.withLock { self.cancel = nil } }
        return body()
    }

    /// Passes on each whole percent once, however often it is called.
    func report(_ share: Double) {
        let now = Int(min(1, max(0, share)) * 100)
        let isNew = lock.withLock {
            guard !stopped, now > percent else { return false }
            percent = now
            return true
        }
        if isNew { onProgress(Double(now) / 100) }
    }
}

/// The private folders in which files are made before they get their place. Nobody sees a file that is not finished,
/// and Lilt takes these folders with it when it quits.
final class StagingFolders: @unchecked Sendable {
    static let shared = StagingFolders()
    private let lock = NSLock()
    private var live: Set<URL> = []

    func opened(_ folder: URL) { lock.withLock { _ = live.insert(folder) } }

    func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
        lock.withLock { _ = live.remove(folder) }
    }

    /// A disk that does not answer any more cannot hold up the quit: what is on it stays there then.
    func removeAll(within time: TimeInterval = 1) {
        let folders = lock.withLock { live }, done = DispatchGroup()
        for folder in folders { DispatchQueue.global(qos: .userInitiated).async(group: done) { self.remove(folder) } }
        _ = done.wait(timeout: .now() + time)
    }
}

/// A file or folder as it was when a transform had made it. Undo takes away nothing that was worked on since.
struct MadeFile: Equatable, Sendable {
    private(set) var url: URL
    private let device: Int32
    private let inode: UInt64
    let size: Int64
    private let modified: [Int]
    /// Stands for everything in a folder. Nil when that is too much to look through.
    private let contents: Int?
    let isFile: Bool

    /// Nil when there is no such file.
    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(url, info: info)
    }

    init(_ url: URL, info: stat) {
        self.url = url
        device = info.st_dev
        inode = UInt64(info.st_ino)
        isFile = info.st_mode & S_IFMT == S_IFREG
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        // The date of a folder itself changes as soon as the Finder shows what is in it.
        size = isFolder ? 0 : Int64(info.st_size)
        modified = isFolder ? [] : [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        contents = isFolder ? Self.contents(of: url) : 0
    }

    /// A rename changes the path but leaves the file and its contents alone.
    func moved(to destination: URL) -> MadeFile {
        var moved = self
        moved.url = URL(fileURLWithPath: destination.path, isDirectory: !isFile && url.hasDirectoryPath)
        return moved
    }

    /// A file that someone replaced or edited stays where it is. One that is just as it was made can be made again, so it also
    /// goes where there is no Trash, as on most network disks.
    func takeAway(using trash: ClipboardShelf.Trash = ClipboardShelf.putInTrash) -> Bool {
        guard let now = MadeFile(url) else { return errno == ENOENT }
        guard now.isUntouched(in: self) else { return false }
        return trash(url) || isFile && unlink(url.path) == 0
    }

    /// Whether this is still what was made. When that cannot be told, it is not.
    func isUntouched(in made: MadeFile) -> Bool { self == made && contents != nil }

    private static func contents(of folder: URL) -> Int? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return nil }
        var parts: [Int] = []
        for case let file as URL in files where file.lastPathComponent != ".DS_Store" {
            guard parts.count < 50_000, let values = try? file.resourceValues(forKeys: keys) else { return nil }
            var part = Hasher()
            // By its place in the folder. The folder's own path can come back in another form, as `/private/tmp` for `/tmp`.
            part.combine(file.pathComponents.suffix(files.level))
            if values.isDirectory != true {
                part.combine(values.fileSize)
                part.combine(values.contentModificationDate)
            }
            parts.append(part.finalize())
        }
        // In whatever order they are listed.
        return parts.reduce(0, &+)
    }
}
