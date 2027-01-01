import CryptoKit
import Foundation
import LiltletKit

/// A folder with a `liltlet.json`: one that came with Lilt, or one that the user put in Lilt's folder.
public struct LiltletFolder: Equatable, Sendable, Identifiable {
    public enum Origin: String, Equatable, Sendable { case lilt, user }

    public enum Content: Equatable, Sendable {
        /// `print` changes with any change to any of its files.
        case ready(LiltletManifest, print: String)
        case broken(LiltletProblem)
    }

    public var url: URL
    public var origin: Origin
    public var content: Content

    public init(url: URL, origin: Origin, content: Content) { (self.url, self.origin, self.content) = (url, origin, content) }

    /// The manifest's, or the folder's name for one that cannot be read.
    public var id: String { manifest?.id ?? "folder:" + url.lastPathComponent }
    public var manifest: LiltletManifest? { if case .ready(let manifest, _) = content { manifest } else { nil } }

    /// What the user agreed to. For one from the user's own folder it is every file as it was then. One that came with Lilt
    /// is part of Lilt, so there it is only what it may do, and an update of Lilt does not ask again.
    public var consent: String? {
        guard case .ready(let manifest, let print) = content else { return nil }
        switch origin {
        case .user: return print
        case .lilt: return "lilt " + ([manifest.access.internet ? "internet" : "", manifest.access.stays ? "stays" : ""] + manifest.access.folders).joined(separator: " ")
        }
    }

    /// Larger than any Liltlet should be, and small enough to be read at every start.
    public static let mostFiles = 400, mostBytes = 20_000_000
    /// What the Finder and git leave behind. It is not read, not copied and no part of a Liltlet.
    private static let passedOver: Set<String> = [".DS_Store", ".git"]

    /// `~/Library/Application Support/Lilt/Liltlets`, where the user's are, and the folder that each may write in.
    public static func home(in support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> (programs: URL, files: URL) {
        let lilt = support.appendingPathComponent("Lilt", isDirectory: true)
        return (lilt.appendingPathComponent("Liltlets", isDirectory: true), lilt.appendingPathComponent("Liltlet Files", isDirectory: true))
    }

    /// Those that came with Lilt first, and then the user's by name. A name that is there twice counts once.
    public static func all(bundled: URL?, own: URL) -> [LiltletFolder] {
        var found: [LiltletFolder] = []
        for (place, origin) in [(bundled, Origin.lilt), (own, .user)] {
            guard let place, let names = try? FileManager.default.contentsOfDirectory(atPath: place.path) else { continue }
            let folders = names.filter { !$0.hasPrefix(".") }.sorted().map { place.appendingPathComponent($0, isDirectory: true) }.filter { isFolder($0) }
            for url in folders {
                var folder = LiltletFolder(url: url, origin: origin, content: read(url, origin))
                if let id = folder.manifest?.id, found.contains(where: { $0.id == id }) {
                    folder.content = .broken(LiltletProblem("id", "another Liltlet is called \(id) too"))
                }
                found.append(folder)
            }
        }
        return found
    }

    private static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    public static func read(_ folder: URL, _ origin: Origin = .user) -> Content {
        do throws(LiltletProblem) {
            let manifest = try manifest(in: folder)
            // The app's signature covers those that came with it.
            return .ready(manifest, print: origin == .lilt ? "" : try print(of: folder))
        } catch { return .broken(error) }
    }

    public static func manifest(in folder: URL) throws(LiltletProblem) -> LiltletManifest {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(LiltletManifest.fileName)) else {
            throw LiltletProblem("", "There is no \(LiltletManifest.fileName) in \(folder.lastPathComponent).")
        }
        return try LiltletManifest.read(data)
    }

    /// Every file below `folder` by its path from there, in order. A link could lead to something that changes without the
    /// Liltlet's folder changing, so there may be none.
    public static func files(in folder: URL) throws(LiltletProblem) -> [String] {
        var files: [String] = [], bytes = 0, waiting = [""]
        while let place = waiting.popLast() {
            let url = place.isEmpty ? folder : folder.appendingPathComponent(place)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { throw LiltletProblem("", "\(place.isEmpty ? "Its folder" : place) cannot be read.") }
            for name in names where !passedOver.contains(name) {
                let path = place.isEmpty ? name : place + "/" + name
                let facts = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(path).path)
                switch facts?[.type] as? FileAttributeType {
                case .typeDirectory: waiting.append(path)
                case .typeRegular:
                    files.append(path)
                    bytes += (facts?[.size] as? NSNumber)?.intValue ?? 0
                case .typeSymbolicLink: throw LiltletProblem("", "\(path) is a link. A Liltlet has all its files in its own folder.")
                default: throw LiltletProblem("", "\(path) is no ordinary file.")
                }
                guard files.count <= mostFiles, bytes <= mostBytes, waiting.count <= mostFiles else {
                    throw LiltletProblem("", "It has more than \(mostFiles) files or \(mostBytes / 1_000_000) MB.")
                }
            }
        }
        return files.sorted()
    }

    /// The SHA-256 of all files, with their names and whether they are programs.
    static func print(of folder: URL) throws(LiltletProblem) -> String {
        var hash = SHA256()
        for path in try files(in: folder) {
            let url = folder.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { throw LiltletProblem("", "\(path) cannot be read.") }
            // The lengths keep the end of one and the start of the next apart.
            hash.update(data: Data("\(path.utf8.count) \(path) \(FileManager.default.isExecutableFile(atPath: url.path)) \(data.count) ".utf8))
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Copies a Liltlet into `own`, in place of the one with the same id. Returns what is there now.
    @discardableResult
    public static func add(_ source: URL, to own: URL) throws(LiltletProblem) -> LiltletFolder {
        let manifest = try manifest(in: source), paths = try files(in: source), files = FileManager.default
        guard paths.contains(manifest.run[0]) else { throw LiltletProblem("run", "\(manifest.run[0]) is not in the folder") }
        let place = own.appendingPathComponent(manifest.id, isDirectory: true)
        guard place.standardizedFileURL.path != source.standardizedFileURL.path else { return LiltletFolder(url: place, origin: .user, content: read(place)) }
        let staged = own.appendingPathComponent("." + UUID().uuidString, isDirectory: true), old = own.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        do {
            defer { [staged, old].forEach { try? files.removeItem(at: $0) } }
            for path in paths {
                let target = staged.appendingPathComponent(path)
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: source.appendingPathComponent(path), to: target)
            }
            // A download loses the mark that makes a file a program.
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.appendingPathComponent(manifest.run[0]).path)
            if files.fileExists(atPath: place.path) { try files.moveItem(at: place, to: old) }
            try files.moveItem(at: staged, to: place)
        } catch { throw LiltletProblem("", error.localizedDescription) }
        return LiltletFolder(url: place, origin: .user, content: read(place))
    }
}

/// What the user decided about one Liltlet.
public struct LiltletChoice: Codable, Equatable, Sendable {
    /// `LiltletFolder.consent` as it was when the user agreed.
    public var consent: String
    public var isOn: Bool

    public init(consent: String, isOn: Bool) { (self.consent, self.isOn) = (consent, isOn) }

    public enum Standing: Equatable, Sendable {
        case on, off
        /// The user has never agreed to it.
        case new
        /// It is no longer what the user agreed to, so it does not run.
        case changed
    }

    public static func standing(of folder: LiltletFolder, _ choice: LiltletChoice?) -> Standing {
        guard let choice, let consent = folder.consent else { return .new }
        guard choice.consent == consent else { return choice.isOn ? .changed : .new }
        return choice.isOn ? .on : .off
    }
}
