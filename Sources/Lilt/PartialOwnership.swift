import Foundation
import LiltCore

struct OwnedRootRecord: Codable, Equatable {
    var volumeUUID: String
    var fileID: UInt64
    var nonce: String
    var parentPath: String
    var name: String
}

struct OwnedJobRecord: Codable, Equatable {
    var volumeUUID: String
    var rootFileID: UInt64
    var jobFileID: UInt64
    var payloadFileID: UInt64?
    var nonce: String
    var parentPath: String
    var rootName: String
    var jobName: String
    var payloadName: String
}

struct OwnershipStore: Codable, Equatable {
    var version = 2
    var legacy: [String] = []
    var jobs: [OwnedJobRecord] = []
    var roots: [OwnedRootRecord] = []
}

protocol ArchiveJournal: AnyObject {
    func object(forKey key: String) -> Any?
    func data(forKey key: String) -> Data?
    func stringArray(forKey key: String) -> [String]?
    func write(_ data: Data, forKey key: String) -> Bool
    func remove(forKey key: String) -> Bool
}

final class DefaultsJournal: ArchiveJournal {
    private let defaults: UserDefaults

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }

    func object(forKey key: String) -> Any? { defaults.object(forKey: key) }
    func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    func stringArray(forKey key: String) -> [String]? { defaults.stringArray(forKey: key) }

    func write(_ data: Data, forKey key: String) -> Bool {
        let previous = defaults.object(forKey: key)
        defaults.set(data, forKey: key)
        if defaults.synchronize() { return true }
        if let previous {
            defaults.set(previous, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        return false
    }

    func remove(forKey key: String) -> Bool {
        let previous = defaults.object(forKey: key)
        defaults.removeObject(forKey: key)
        if defaults.synchronize() { return true }
        if let previous { defaults.set(previous, forKey: key) }
        return false
    }
}

final class OwnedArchiveJob {
    private let ledger: PartialArchiveLedger
    private let record: OwnedJobRecord
    private let rootFD: Int32
    private let jobFD: Int32
    private let destinationFD: Int32
    private let gate = NSLock()
    private var finished = false

    fileprivate init(ledger: PartialArchiveLedger, record: OwnedJobRecord, rootFD: Int32, jobFD: Int32, destinationFD: Int32) {
        self.ledger = ledger
        self.record = record
        self.rootFD = rootFD
        self.jobFD = jobFD
        self.destinationFD = destinationFD
    }

    deinit {
        close(rootFD)
        close(jobFD)
        close(destinationFD)
    }

    /// Where the file is now: under the first numbered name that nothing had. Nil when it was not placed.
    func publish(as name: String) -> MadeFile? {
        gate.lock()
        defer { gate.unlock() }
        guard !finished, PartialArchiveLedger.singleComponent(name) else { return nil }
        var info = stat()
        guard fstatat(jobFD, record.payloadName, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, UInt64(info.st_ino) == record.payloadFileID else { return nil }
        for n in 1...10_000 {
            let candidate = FileNaming.numbered(name, n)
            guard PartialArchiveLedger.singleComponent(candidate) else { return nil }
            if renameatx_np(jobFD, record.payloadName, destinationFD, candidate, UInt32(RENAME_EXCL)) == 0 {
                return MadeFile(URL(fileURLWithPath: record.parentPath, isDirectory: true).appendingPathComponent(candidate), info: info)
            }
            if errno != EEXIST { return nil }
        }
        return nil
    }

    func finish() {
        gate.lock()
        defer { gate.unlock() }
        guard !finished else { return }
        finished = true
        ledger.retire(record, rootFD: rootFD, jobFD: jobFD, ownsBusy: true)
    }
}

final class PartialArchiveLedger: @unchecked Sendable {
    static let shared: PartialArchiveLedger = {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.lilt.Lilt", isDirectory: true)
        return PartialArchiveLedger(defaults: .standard, leaseURL: directory.appendingPathComponent("partial-archive.lock"))
    }()
    static let storageKey = "partialArchiveJobs"
    static let legacyKey = "partialArchives"

    fileprivate static let nonceKey = "com.lilt.nonce"
    private static let allowedKeys: Set<String> = ["version", "legacy", "jobs", "roots"]

    private struct JobKey: Hashable {
        var volumeUUID: String
        var jobFileID: UInt64
        var nonce: String
    }

    private let lock = NSLock()
    private let journal: ArchiveJournal
    private let leaseFD: Int32
    private var managing: Bool { leaseFD >= 0 }
    private var store = OwnershipStore()
    private var foreign = false
    private var accepting = true
    private var busy: Set<JobKey> = []
    private var retiring: Set<JobKey> = []
    private var recovery: Task<Void, Never>?

    convenience init(defaults: UserDefaults, leaseURL: URL) {
        self.init(journal: DefaultsJournal(defaults), leaseURL: leaseURL)
    }

    init(journal: ArchiveJournal, leaseURL: URL) {
        self.journal = journal
        let claimed = Self.claimLease(leaseURL)
        self.leaseFD = claimed
        guard claimed >= 0 else { return }
        load()
        migrateLegacy()
    }

    deinit {
        if leaseFD >= 0 { close(leaseFD) }
    }

    private static func claimLease(_ url: URL) -> Int32 {
        let name = url.lastPathComponent
        guard singleComponent(name) else { return -1 }
        let parentFD = pinLeaseParent(url.deletingLastPathComponent())
        guard parentFD >= 0 else { return -1 }
        defer { close(parentFD) }
        guard acceptedLeaseParent(parentFD), ancestryBlocksReplacement(parentFD) else { return -1 }
        return openLeaseEntry(parentFD, name)
    }

    private static func pinLeaseParent(_ url: URL) -> Int32 {
        let existing = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if existing >= 0 { return existing }
        guard errno == ENOENT else { return -1 }
        let name = url.lastPathComponent
        guard singleComponent(name) else { return -1 }
        let grand = url.deletingLastPathComponent()
        if grand.path == url.path { return -1 }
        let grandFD = open(grand.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard grandFD >= 0 else { return -1 }
        defer { close(grandFD) }
        guard directoryOwnedAndPrivate(grandFD), ancestorACLAllows(grandFD),
              ancestryBlocksReplacement(grandFD) else { return -1 }
        if mkdirat(grandFD, name, 0o700) != 0 && errno != EEXIST { return -1 }
        return openat(grandFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    private static func directoryOwnedAndPrivate(_ fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return false }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { return false }
        guard info.st_mode & 0o022 == 0 else { return false }
        return ownershipEnforced(fd)
    }

    private static func acceptedLeaseParent(_ fd: Int32) -> Bool {
        directoryOwnedAndPrivate(fd) && extendedACL(fd) == .absent
    }

    /// Stops another user from renaming the lease parent out of the path. A group- or other-writable
    /// ancestor can replace its child unless the sticky bit keeps the current user's entry. Only root
    /// or the effective uid may own an ancestor, because another owner can change that directory's mode.
    /// Each directory in the walk, including the start, must have an absent ACL or deny-only entries.
    private static func ancestryBlocksReplacement(_ start: Int32) -> Bool {
        let current = dup(start)
        guard current >= 0 else { return false }
        return walkLeaseAncestors(current)
    }

    private static func walkLeaseAncestors(_ fd: Int32) -> Bool {
        var current = fd
        for _ in 0..<64 {
            if !ancestorACLAllows(current) {
                close(current)
                return false
            }
            var info = stat()
            if fstat(current, &info) != 0 {
                close(current)
                return false
            }
            let parent = openat(current, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if parent < 0 {
                close(current)
                return false
            }
            var parentInfo = stat()
            if fstat(parent, &parentInfo) != 0 {
                close(parent)
                close(current)
                return false
            }
            if parentInfo.st_dev == info.st_dev && parentInfo.st_ino == info.st_ino {
                close(parent)
                close(current)
                return true
            }
            if !ancestorCoordinates(parentInfo, info)
                || (parentInfo.st_dev != info.st_dev && !ownershipEnforced(parent)) {
                close(parent)
                close(current)
                return false
            }
            close(current)
            current = parent
        }
        close(current)
        return false
    }

    private static func ancestorCoordinates(_ parent: stat, _ child: stat) -> Bool {
        if parent.st_uid != 0 && parent.st_uid != geteuid() { return false }
        if parent.st_mode & 0o022 == 0 { return true }
        if (parent.st_mode & S_ISVTX) != 0 && child.st_uid == geteuid() { return true }
        return false
    }

    private static func openLeaseEntry(_ parentFD: Int32, _ name: String) -> Int32 {
        for _ in 0..<2 {
            var pre = stat()
            if fstatat(parentFD, name, &pre, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno != ENOENT { return -1 }
                let created = openat(
                    parentFD, name,
                    O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
                    0o600)
                if created >= 0 {
                    if acceptedOpenLease(parentFD, name, created) { return created }
                    close(created)
                    return -1
                }
                if errno == EEXIST { continue }
                return -1
            }
            guard pre.st_mode & S_IFMT == S_IFREG, pre.st_uid == geteuid(), pre.st_nlink == 1,
                  pre.st_mode & 0o077 == 0 else {
                return -1
            }
            let opened = openat(parentFD, name, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard opened >= 0 else { return -1 }
            if acceptedOpenLease(parentFD, name, opened) { return opened }
            close(opened)
            return -1
        }
        return -1
    }

    private static func acceptedOpenLease(_ parentFD: Int32, _ name: String, _ fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return false }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & 0o077 == 0 else {
            return false
        }
        guard extendedACL(fd) == .absent, ownershipEnforced(fd) else { return false }
        guard leaseBindingMatches(parentFD, name, info) else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        var held = stat()
        guard fstat(fd, &held) == 0, held.st_dev == info.st_dev, held.st_ino == info.st_ino else {
            return false
        }
        return leaseBindingMatches(parentFD, name, held)
    }

    private static func leaseBindingMatches(_ parentFD: Int32, _ name: String, _ opened: stat) -> Bool {
        var entry = stat()
        guard fstatat(parentFD, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return entry.st_dev == opened.st_dev && entry.st_ino == opened.st_ino
            && entry.st_mode & S_IFMT == S_IFREG
    }

    private func jobKey(_ record: OwnedJobRecord) -> JobKey {
        JobKey(volumeUUID: record.volumeUUID, jobFileID: record.jobFileID, nonce: record.nonce)
    }

    func legacyPaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if !managing || foreign { return journal.stringArray(forKey: Self.legacyKey) ?? [] }
        return store.legacy
    }

    func ownedJobs() -> [OwnedJobRecord] {
        lock.lock()
        defer { lock.unlock() }
        return store.jobs
    }

    func copy(_ archive: URL, into destination: URL) -> OwnedArchiveJob? {
        guard canCreate() else { return nil }
        guard let uuid = Self.volumeUUID(destination), Self.volumeSupportsOwnership(destination) else { return nil }
        let destinationFD = open(destination.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard destinationFD >= 0 else { return nil }
        guard Self.ownershipEnforced(destinationFD) else {
            close(destinationFD)
            return nil
        }
        guard let root = pinRoot(destinationFD: destinationFD, parentPath: destination.path, uuid: uuid) else {
            close(destinationFD)
            return nil
        }
        guard var made = makeJob(root: root, parentPath: destination.path, uuid: uuid) else {
            close(root.fd)
            close(destinationFD)
            return nil
        }
        let input = open(archive.path, O_RDONLY | O_CLOEXEC)
        guard input >= 0 else {
            releaseFailed(record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
            return nil
        }
        defer { close(input) }
        var source = stat()
        guard fstat(input, &source) == 0, source.st_mode & S_IFMT == S_IFREG else {
            releaseFailed(record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
            return nil
        }
        let payload = openat(made.jobFD, made.record.payloadName, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard payload >= 0 else {
            releaseFailed(record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
            return nil
        }
        var payloadInfo = stat()
        guard fstat(payload, &payloadInfo) == 0 else {
            close(payload)
            releaseFailed(record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
            return nil
        }
        made.record.payloadFileID = UInt64(payloadInfo.st_ino)
        guard rememberPayload(made.record) else {
            releaseFailed(record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
            close(payload)
            return nil
        }
        let copied = fcopyfile(input, payload, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
            && fchmod(payload, source.st_mode & 0o777) == 0
            && fsync(payload) == 0
        close(payload)
        guard copied else {
            releaseFailed(record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
            return nil
        }
        return OwnedArchiveJob(ledger: self, record: made.record, rootFD: root.fd, jobFD: made.jobFD, destinationFD: destinationFD)
    }

    private func releaseFailed(record: OwnedJobRecord, rootFD: Int32, jobFD: Int32, destinationFD: Int32) {
        retire(record, rootFD: rootFD, jobFD: jobFD, ownsBusy: true)
        close(rootFD)
        close(jobFD)
        close(destinationFD)
    }

    func removeLeftovers() async {
        guard holdsLease() else { return }
        let task = startRecovery()
        await task.value
        finishRecovery(task)
    }

    private func startRecovery() -> Task<Void, Never> {
        lock.lock()
        if let recovery {
            lock.unlock()
            return recovery
        }
        let created = Task.detached { [self] in
            self.recover()
        }
        recovery = created
        lock.unlock()
        return created
    }

    private func finishRecovery(_ task: Task<Void, Never>) {
        lock.lock()
        if recovery == task { recovery = nil }
        lock.unlock()
    }

    func removeLive() {
        lock.lock()
        guard managing else {
            lock.unlock()
            return
        }
        accepting = false
        let idle = store.jobs.filter { !busy.contains(jobKey($0)) && !retiring.contains(jobKey($0)) }
        lock.unlock()
        for job in idle { retire(job, rootFD: nil, jobFD: nil, ownsBusy: false) }
    }

    fileprivate func retire(_ record: OwnedJobRecord, rootFD: Int32?, jobFD: Int32?, ownsBusy: Bool) {
        let id = jobKey(record)
        lock.lock()
        guard managing else {
            lock.unlock()
            return
        }
        if !ownsBusy && (busy.contains(id) || retiring.contains(id)) {
            lock.unlock()
            return
        }
        if retiring.contains(id) {
            lock.unlock()
            return
        }
        retiring.insert(id)
        lock.unlock()
        let removed = removeOwnedPayload(record, rootFD: rootFD, jobFD: jobFD)
        lock.lock()
        retiring.remove(id)
        if ownsBusy { busy.remove(id) }
        if removed {
            store.jobs.removeAll { jobKey($0) == id }
            if !writeStore() {
                store.jobs.append(record)
            }
        }
        lock.unlock()
    }

    private func recover() {
        migrateLegacy()
        lock.lock()
        let jobs = foreign ? [] : store.jobs
        lock.unlock()
        for job in jobs { retire(job, rootFD: nil, jobFD: nil, ownsBusy: false) }
    }

    private func holdsLease() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return managing
    }

    private func canCreate() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return managing && accepting && !foreign
    }

    private func load() {
        guard journal.object(forKey: Self.storageKey) != nil else {
            store = OwnershipStore()
            foreign = false
            return
        }
        guard let data = journal.data(forKey: Self.storageKey), !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: Self.allowedKeys),
              object["version"] as? Int == 2,
              let decoded = try? JSONDecoder().decode(OwnershipStore.self, from: data),
              decoded.version == 2 else {
            foreign = true
            store = OwnershipStore()
            return
        }
        foreign = false
        store = decoded
    }

    private func migrateLegacy() {
        lock.lock()
        defer { lock.unlock() }
        guard managing, !foreign else { return }
        let incoming = journal.stringArray(forKey: Self.legacyKey) ?? []
        guard !incoming.isEmpty else { return }
        let previous = store.legacy
        for path in incoming where !store.legacy.contains(path) {
            store.legacy.append(path)
        }
        if store.legacy != previous {
            guard writeStore() else {
                store.legacy = previous
                return
            }
        }
        _ = journal.remove(forKey: Self.legacyKey)
    }

    @discardableResult
    private func writeStore() -> Bool {
        guard managing, !foreign else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(store) else { return false }
        return journal.write(data, forKey: Self.storageKey)
    }

    private func pinRoot(destinationFD: Int32, parentPath: String, uuid: String) -> (fd: Int32, record: OwnedRootRecord)? {
        if let existing = reuseRoot(destinationFD: destinationFD, parentPath: parentPath, uuid: uuid) {
            return existing
        }
        guard let namespace = openNamespace(
            appropriateFor: URL(fileURLWithPath: parentPath, isDirectory: true), uuid: uuid) else { return nil }
        defer {
            removeNamespace(namespace)
            close(namespace.fd)
        }
        for _ in 0..<8 {
            guard let placed = placeRoot(namespace: namespace.fd, destinationFD: destinationFD, parentPath: parentPath, uuid: uuid) else {
                continue
            }
            return placed
        }
        return nil
    }

    /// Makes a new directory on the destination's volume. `create: true` never returns one that was there.
    private func openNamespace(appropriateFor destination: URL, uuid: String) -> (fd: Int32, url: URL)? {
        guard let url = try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true) else {
            return nil
        }
        let fd = open(url.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard privateDirectory(fd, uuid: uuid) else {
            close(fd)
            return nil
        }
        return (fd, url)
    }

    /// Takes away the directory `openNamespace` made, if it is empty and its path still leads to it.
    /// The look inside comes first because `AT_REMOVEDIR` deletes `._` files along with a directory
    /// that holds nothing else.
    private func removeNamespace(_ namespace: (fd: Int32, url: URL)) {
        // For looking up names only: macOS may refuse to let an app list the folder these are kept in.
        let parent = open(namespace.url.deletingLastPathComponent().path, O_EXEC | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return }
        defer { close(parent) }
        let name = namespace.url.lastPathComponent
        var opened = stat()
        var entry = stat()
        guard Self.singleComponent(name), fstat(namespace.fd, &opened) == 0,
              fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino,
              Self.directoryIsEmpty(namespace.fd) else { return }
        _ = unlinkat(parent, name, AT_REMOVEDIR)
    }

    private func placeRoot(namespace: Int32, destinationFD: Int32, parentPath: String, uuid: String) -> (fd: Int32, record: OwnedRootRecord)? {
        let name = component("r")
        guard Self.singleComponent(name), mkdirat(namespace, name, 0o700) == 0 else { return nil }
        let fd = openat(namespace, name, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            _ = unlinkat(namespace, name, AT_REMOVEDIR)
            return nil
        }
        let nonce = randomNonce()
        var info = stat()
        guard fchmod(fd, 0o700) == 0, writeNonce(fd, nonce), fstat(fd, &info) == 0 else {
            close(fd)
            _ = unlinkat(namespace, name, AT_REMOVEDIR)
            return nil
        }
        let record = OwnedRootRecord(volumeUUID: uuid, fileID: UInt64(info.st_ino), nonce: nonce, parentPath: parentPath, name: name)
        guard rememberRoot(record) else {
            close(fd)
            _ = unlinkat(namespace, name, AT_REMOVEDIR)
            return nil
        }
        guard renameatx_np(namespace, name, destinationFD, name, UInt32(RENAME_EXCL)) == 0 else {
            close(fd)
            _ = unlinkat(namespace, name, AT_REMOVEDIR)
            forgetRoot(record)
            return nil
        }
        guard identity(fd, fileID: record.fileID, nonce: nonce, uuid: uuid), privateDirectory(fd, uuid: uuid) else {
            close(fd)
            return nil
        }
        return (fd, record)
    }

    private func reuseRoot(destinationFD: Int32, parentPath: String, uuid: String) -> (fd: Int32, record: OwnedRootRecord)? {
        let roots = lockedRoots().filter { $0.volumeUUID == uuid && $0.parentPath == parentPath && Self.singleComponent($0.name) }
        for record in roots {
            let fd = openat(destinationFD, record.name, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            if identity(fd, fileID: record.fileID, nonce: record.nonce, uuid: uuid), privateDirectory(fd, uuid: uuid) {
                return (fd, record)
            }
            close(fd)
        }
        return nil
    }

    private func makeJob(root: (fd: Int32, record: OwnedRootRecord), parentPath: String, uuid: String) -> (record: OwnedJobRecord, jobFD: Int32)? {
        let name = component("j")
        guard Self.singleComponent(name), mkdirat(root.fd, name, 0o700) == 0 else { return nil }
        let jobFD = openat(root.fd, name, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard jobFD >= 0 else {
            _ = unlinkat(root.fd, name, AT_REMOVEDIR)
            return nil
        }
        let nonce = randomNonce()
        var info = stat()
        guard fchmod(jobFD, 0o700) == 0, writeNonce(jobFD, nonce), fstat(jobFD, &info) == 0,
              privateDirectory(jobFD, uuid: uuid) else {
            close(jobFD)
            _ = unlinkat(root.fd, name, AT_REMOVEDIR)
            return nil
        }
        let record = OwnedJobRecord(
            volumeUUID: uuid, rootFileID: root.record.fileID, jobFileID: UInt64(info.st_ino), payloadFileID: nil,
            nonce: nonce, parentPath: parentPath, rootName: root.record.name, jobName: name, payloadName: "payload")
        guard rememberJob(record) else {
            close(jobFD)
            _ = unlinkat(root.fd, name, AT_REMOVEDIR)
            return nil
        }
        return (record, jobFD)
    }

    private func removeOwnedPayload(_ record: OwnedJobRecord, rootFD givenRoot: Int32?, jobFD givenJob: Int32?) -> Bool {
        guard Self.singleComponent(record.rootName), Self.singleComponent(record.jobName), Self.singleComponent(record.payloadName) else {
            return false
        }
        let openedRoot: Int32
        let openedJob: Int32
        let closeRoot: Bool
        let closeJob: Bool
        if let givenRoot, let givenJob {
            openedRoot = givenRoot
            openedJob = givenJob
            closeRoot = false
            closeJob = false
        } else {
            let parent = open(record.parentPath, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { return false }
            defer { close(parent) }
            openedRoot = openat(parent, record.rootName, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard openedRoot >= 0 else { return false }
            openedJob = openat(openedRoot, record.jobName, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard openedJob >= 0 else {
                close(openedRoot)
                return false
            }
            closeRoot = true
            closeJob = true
        }
        defer {
            if closeRoot { close(openedRoot) }
            if closeJob { close(openedJob) }
        }
        guard identity(openedRoot, fileID: record.rootFileID, nonce: nonceForRoot(record), uuid: record.volumeUUID),
              privateDirectory(openedRoot, uuid: record.volumeUUID),
              identity(openedJob, fileID: record.jobFileID, nonce: record.nonce, uuid: record.volumeUUID),
              privateDirectory(openedJob, uuid: record.volumeUUID) else {
            return false
        }
        if let payloadID = record.payloadFileID {
            var info = stat()
            let stated = fstatat(openedJob, record.payloadName, &info, AT_SYMLINK_NOFOLLOW)
            if stated == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, UInt64(info.st_ino) == payloadID else { return false }
                guard unlinkat(openedJob, record.payloadName, 0) == 0 else { return false }
            } else if errno != ENOENT {
                return false
            }
        } else if !Self.directoryIsEmpty(openedJob) {
            return false
        }
        guard Self.directoryIsEmpty(openedJob) else { return false }
        return unlinkat(openedRoot, record.jobName, AT_REMOVEDIR) == 0
    }

    private func nonceForRoot(_ record: OwnedJobRecord) -> String {
        lock.lock()
        defer { lock.unlock() }
        return store.roots.first {
            $0.volumeUUID == record.volumeUUID && $0.fileID == record.rootFileID
                && $0.nonce.isEmpty == false && $0.name == record.rootName
        }?.nonce ?? ""
    }

    private func identity(_ fd: Int32, fileID: UInt64, nonce: String, uuid: String) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, UInt64(info.st_ino) == fileID, nonceMatches(fd, nonce) else { return false }
        return Self.volumeUUID(of: fd) == uuid
    }

    private func privateDirectory(_ fd: Int32, uuid: String) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return false }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { return false }
        guard Self.extendedACL(fd) == .absent else { return false }
        guard Self.ownershipEnforced(fd) else { return false }
        return Self.volumeUUID(of: fd) == uuid
    }

    /// Evidence from `acl_get_fd_np` for `ACL_TYPE_EXTENDED`.
    /// No extended ACL returns nil and `ENOENT`, including after an empty ACL is stored.
    private enum ACLEvidence {
        case absent
        case denyOnly
        case granting
        case unknown
    }

    private static func ancestorACLAllows(_ fd: Int32) -> Bool {
        switch extendedACL(fd) {
        case .absent, .denyOnly:
            return true
        case .granting, .unknown:
            return false
        }
    }

    private static func extendedACL(_ fd: Int32) -> ACLEvidence {
        errno = 0
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            return errno == ENOENT ? .absent : .unknown
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var entryID = ACL_FIRST_ENTRY.rawValue
        var sawDeny = false
        // `ACL_MAX_ENTRIES` is 128. Stop rather than treat a missing end as permission.
        for _ in 0..<128 {
            errno = 0
            let result = acl_get_entry(acl, entryID, &entry)
            if result != 0 {
                // Measured end of a readable list is -1 and `EINVAL`, including a repeated next call.
                if sawDeny && errno == EINVAL { return .denyOnly }
                return .unknown
            }
            guard let entry else { return .unknown }
            var tag = ACL_UNDEFINED_TAG
            if acl_get_tag_type(entry, &tag) != 0 { return .unknown }
            if tag == ACL_EXTENDED_DENY {
                sawDeny = true
            } else if tag == ACL_EXTENDED_ALLOW {
                return .granting
            } else {
                return .unknown
            }
            entryID = ACL_NEXT_ENTRY.rawValue
        }
        return .unknown
    }

    /// `MNT_IGNORE_OWNERSHIP` is a mount flag. Foundation capability bits do not report it.
    private static func ownershipEnforced(_ fd: Int32) -> Bool {
        var info = statfs()
        guard fstatfs(fd, &info) == 0 else { return false }
        return info.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0
    }

    private func rememberRoot(_ record: OwnedRootRecord) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !foreign else { return false }
        store.roots.append(record)
        if writeStore() { return true }
        store.roots.removeAll { $0.volumeUUID == record.volumeUUID && $0.fileID == record.fileID && $0.nonce == record.nonce }
        return false
    }

    private func forgetRoot(_ record: OwnedRootRecord) {
        lock.lock()
        defer { lock.unlock() }
        store.roots.removeAll { $0.volumeUUID == record.volumeUUID && $0.fileID == record.fileID && $0.nonce == record.nonce }
        if !writeStore() { store.roots.append(record) }
    }

    private func rememberJob(_ record: OwnedJobRecord) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !foreign, accepting else { return false }
        store.jobs.append(record)
        let id = jobKey(record)
        busy.insert(id)
        if writeStore() { return true }
        store.jobs.removeAll { jobKey($0) == id }
        busy.remove(id)
        return false
    }

    private func rememberPayload(_ record: OwnedJobRecord) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !foreign, let index = store.jobs.firstIndex(where: { jobKey($0) == jobKey(record) }) else {
            return false
        }
        store.jobs[index].payloadFileID = record.payloadFileID
        if writeStore() { return true }
        store.jobs[index].payloadFileID = nil
        return false
    }

    private func lockedRoots() -> [OwnedRootRecord] {
        lock.lock()
        defer { lock.unlock() }
        return store.roots
    }

    private func writeNonce(_ fd: Int32, _ nonce: String) -> Bool {
        let bytes = Array(nonce.utf8)
        return bytes.withUnsafeBytes { raw in
            fsetxattr(fd, Self.nonceKey, raw.baseAddress, raw.count, 0, 0) == 0
        }
    }

    private func nonceMatches(_ fd: Int32, _ nonce: String) -> Bool {
        let expected = Array(nonce.utf8)
        var buffer = [UInt8](repeating: 0, count: expected.count + 1)
        let count = buffer.withUnsafeMutableBytes { raw in
            fgetxattr(fd, Self.nonceKey, raw.baseAddress, raw.count, 0, 0)
        }
        guard count == expected.count else { return false }
        return Array(buffer.prefix(count)) == expected
    }

    /// True only when the whole directory was read and holds nothing. Opens it again, because a
    /// `dup` shares its place in the listing with `fd` and would go on from where the last look ended.
    static func directoryIsEmpty(_ fd: Int32) -> Bool {
        let fresh = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fresh >= 0 else { return false }
        guard let dir = fdopendir(fresh) else {
            close(fresh)
            return false
        }
        defer { closedir(dir) }
        while true {
            errno = 0
            guard let entry = readdir(dir) else { return errno == 0 }
            let name = entryName(entry)
            if name != "." && name != ".." { return false }
        }
    }

    private func component(_ kind: String) -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        arc4random_buf(&bytes, 8)
        return ".lilt-\(kind)-" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&bytes, 16)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    fileprivate static func singleComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count < 255
            && !name.contains("/") && !name.contains("\0")
    }

    /// An entry is only as long as its name, not the 1024 bytes `d_name` is declared with, so
    /// reading `d_name` as a value can run past the end of `readdir`'s buffer.
    static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        let name = UnsafeRawPointer(entry) + MemoryLayout<dirent>.offset(of: \.d_name)!
        return String(decoding: UnsafeRawBufferPointer(start: name, count: Int(entry.pointee.d_namlen)), as: UTF8.self)
    }

    /// Volume UUID from the open directory. `st_dev` is not used: it changes when a volume is
    /// detached and attached again. A missing UUID fails the caller closed.
    private static func volumeUUID(of fd: Int32) -> String? {
        var attr = attrlist()
        attr.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        // `getattrlist` requires `ATTR_VOL_INFO` with any volume attribute. It adds nothing to the buffer.
        attr.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        var buffer = [UInt8](repeating: 0, count: 20)
        let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return fgetattrlist(fd, &attr, base, raw.count, 0)
        }
        guard rc == 0, buffer.count >= 20 else { return nil }
        let length = UInt32(buffer[0]) | (UInt32(buffer[1]) << 8) | (UInt32(buffer[2]) << 16) | (UInt32(buffer[3]) << 24)
        guard length >= 20 else { return nil }
        return UUID(uuid: (
            buffer[4], buffer[5], buffer[6], buffer[7],
            buffer[8], buffer[9], buffer[10], buffer[11],
            buffer[12], buffer[13], buffer[14], buffer[15],
            buffer[16], buffer[17], buffer[18], buffer[19]
        )).uuidString
    }

    private static func volumeUUID(_ url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    private static func volumeSupportsOwnership(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [
            .volumeUUIDStringKey, .volumeSupportsPersistentIDsKey, .volumeSupportsExclusiveRenamingKey,
            .volumeSupportsAccessPermissionsKey, .volumeSupportsExtendedSecurityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return false }
        return values.volumeUUIDString != nil
            && values.volumeSupportsPersistentIDs == true
            && values.volumeSupportsExclusiveRenaming == true
            && values.volumeSupportsAccessPermissions == true
            && values.volumeSupportsExtendedSecurity == true
    }
}
