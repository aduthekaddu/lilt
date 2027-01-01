import CryptoKit
import Darwin
import Foundation

/// What is at the place of an agent's settings file.
public enum AgentSettingsFile: Equatable, Sendable {
    case missing
    case present(Data, mode: Int)

    var data: Data? { if case .present(let data, _) = self { data } else { nil } }
    /// Who may read it. A new file is closed to others.
    var mode: Int { if case .present(_, let mode) = self { mode } else { 0o600 } }
    /// Tells two contents apart without keeping them.
    var mark: String? { data.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
}

/// A settings file as it was before Lilt changed it. Its folder holds the file itself, so a person can also put it back by hand.
public struct AgentSettingsCopy: Equatable, Sendable, Identifiable {
    /// The change it was made for.
    public enum Reason: String, Codable, Sendable { case connect, disconnect, limits, restore }

    struct About: Equatable, Codable {
        var savedAt: Date
        var reason: Reason
        /// Where the file was, with links followed.
        var path: String
        /// Nil when there was no file.
        var name: String?
        var mode: Int?
        /// The mark of what Lilt wrote in its place. Nil when it took the file away.
        var wrote: String?

        /// Whether Lilt can have written it, also on a Mac whose clock is wrong. A damaged date would push out good copies.
        var isPossible: Bool { (0...0o7777).contains(mode ?? 0) && (0...10_000_000_000).contains(savedAt.timeIntervalSince1970) }
    }

    public let folder: URL
    let about: About

    public var id: String { folder.lastPathComponent }
    /// A folder can have two paths on a Mac, and a copy is the same one by either.
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.about == b.about }
    public var savedAt: Date { about.savedAt }
    public var reason: Reason { about.reason }

    func read() throws -> AgentSettingsFile {
        guard let name = about.name else { return .missing }
        return .present(try Data(contentsOf: folder.appendingPathComponent((name as NSString).lastPathComponent)), mode: about.mode ?? 0o600)
    }
}

/// The copies of one agent's settings file. Each is a folder that appears whole, so a crash leaves none that is half there.
struct AgentSettingsCopies {
    /// The first copy, from before Lilt ever changed the file, and the newest ones.
    static let most = 5
    private static let aboutName = "about.json"
    private static let unfinished = ".unfinished-"

    let folder: URL

    init(_ target: AgentHookTarget, home: URL) {
        folder = home.appendingPathComponent("Library/Application Support/Lilt/Backups/\(target.rawValue)", isDirectory: true)
    }

    /// The newest first. A folder that is not a copy is left out, and left alone.
    var all: [AgentSettingsCopy] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.compactMap(Self.copy(in:)).sorted { $0.savedAt > $1.savedAt }
    }

    private static func copy(in folder: URL) -> AgentSettingsCopy? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(aboutName)),
              let about = try? JSONDecoder().decode(AgentSettingsCopy.About.self, from: data), about.isPossible else { return nil }
        return AgentSettingsCopy(folder: folder, about: about)
    }

    /// Keeps `change.before`, and reads it back before it says so.
    func save(_ change: AgentSettingsChange, at now: Date) throws -> AgentSettingsCopy {
        let files = FileManager.default
        let own = folder.appendingPathComponent(Self.unfinished + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: own) }
        // A clock that was set back must not make this copy look like an old one.
        let savedAt = max(now, all.first.map { $0.savedAt.addingTimeInterval(0.001) } ?? now)
        var about = AgentSettingsCopy.About(savedAt: savedAt, reason: change.edit.reason, path: change.file.path, wrote: change.after.mark)
        if case .present(let data, let mode) = change.before {
            // Two files in one folder need two names.
            let name = change.file.lastPathComponent == Self.aboutName ? "settings.json" : change.file.lastPathComponent
            (about.name, about.mode) = (name, mode)
            try PrivateFile.create(data, at: own.appendingPathComponent(name))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try PrivateFile.create(encoder.encode(about), at: own.appendingPathComponent(Self.aboutName))
        guard try AgentSettingsCopy(folder: own, about: about).read() == change.before else { throw CocoaError(.fileWriteUnknown) }
        let place = free(Self.name(savedAt))
        try files.moveItem(at: own, to: place)
        // As `all` finds it: a date loses a little on its way through the file.
        guard let copy = Self.copy(in: place) else { throw CocoaError(.fileWriteUnknown) }
        return copy
    }

    func remove(_ copy: AgentSettingsCopy) { try? FileManager.default.removeItem(at: copy.folder) }

    /// Runs after a change, so a change that fails never costs a copy.
    func prune(at now: Date) {
        // The one that Undo puts back stays too. After several ways back and forth it is not among the newest.
        let all = all, undo = all.first { $0.reason != .restore }
        for copy in all.dropFirst(Self.most - 1).dropLast() where copy != undo { remove(copy) }
        PrivateFile.sweep(folder, prefix: Self.unfinished, type: .typeDirectory, at: now)
    }

    /// As the Mac names its screenshots.
    private static func name(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return format.string(from: date)
    }

    private func free(_ name: String) -> URL {
        let names = [name] + (2...99).map { "\(name) (\($0))" } + ["\(name) \(UUID().uuidString)"]
        let places = names.map { folder.appendingPathComponent($0, isDirectory: true) }
        return places.first { !FileManager.default.fileExists(atPath: $0.path) } ?? places[places.count - 1]
    }
}

/// Files that can hold keys and passwords, so they are never open to others, not even while they are written.
enum PrivateFile {
    /// Makes a new file, and returns once it is on the disk and says what it should.
    static func create(_ data: Data, at place: URL, mode: Int = 0o600) throws {
        let descriptor = open(place.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        guard fchmod(descriptor, mode_t(mode)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try handle.synchronize()
        try handle.close()
        guard try Data(contentsOf: place) == data else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Takes away what a run that ended halfway left behind. Another run may be writing one right now, so only old ones go,
    /// and only what has the exact name and type Lilt gives them. Whatever else is there is somebody's own.
    static func sweep(_ folder: URL, prefix: String, type: FileAttributeType, at now: Date) {
        let files = FileManager.default
        let found = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for item in found where item.lastPathComponent.hasPrefix(prefix) {
            let suffix = String(item.lastPathComponent.dropFirst(prefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix,
                  let attributes = try? files.attributesOfItem(atPath: item.path),
                  attributes[.type] as? FileAttributeType == type,
                  let date = attributes[.modificationDate] as? Date, now.timeIntervalSince(date) > 3600 else { continue }
            try? files.removeItem(at: item)
        }
    }
}
