import Foundation

/// What a Liltlet may do beyond showing its card. Without any of it, it can reach neither the internet nor the user's files.
public struct LiltletAccess: Equatable, Sendable {
    public var internet: Bool
    /// Folders in the user's home that it may read, as `~/Projects`. It can change nothing there.
    public var folders: [String]
    /// It may go on after its page is closed, and then shows on the closed island.
    public var stays: Bool

    public init(internet: Bool = false, folders: [String] = [], stays: Bool = false) { (self.internet, self.folders, self.stays) = (internet, folders, stays) }
}

/// `liltlet.json`, the file that makes a folder a Liltlet.
public struct LiltletManifest: Equatable, Sendable {
    public static let fileName = "liltlet.json"
    /// The version of the format and of the messages. Raised when an older Lilt could not read the new one.
    public static let version = 1

    public var id: String
    public var name: String
    /// Its author's words about it.
    public var detail: String
    public var author: String?
    public var version: String?
    public var symbol: String
    public var accent: String?
    /// The program in its folder, and what it is given.
    public var run: [String]
    public var access: LiltletAccess

    public init(id: String, name: String, detail: String, author: String? = nil, version: String? = nil, symbol: String = Self.defaultSymbol, accent: String? = nil,
                run: [String], access: LiltletAccess = LiltletAccess()) {
        (self.id, self.name, self.detail, self.author, self.version) = (id, name, detail, author, version)
        (self.symbol, self.accent, self.run, self.access) = (symbol, accent, run, access)
    }

    public static let defaultSymbol = "puzzlepiece.extension.fill"

    /// Names that would pass for Lilt's own, or for macOS asking something.
    private static let taken: Set<String> = [
        "lilt", "home", "now playing", "timers", "timer", "agents", "coding agents", "upcoming events", "scripts", "stay awake", "shelf", "clipboard", "notes", "vitals",
        "battery", "quick line", "duo", "settings", "system settings", "macos", "apple", "finder", "keychain", "keychain access", "passwords", "security",
    ]

    public static func read(_ data: Data) throws(LiltletProblem) -> LiltletManifest { try readAll(data).manifest }

    /// The same, with the names that Lilt does not know and passes over.
    public static func readAll(_ data: Data) throws(LiltletProblem) -> (manifest: LiltletManifest, unknown: [String]) {
        guard data.count <= 64 * 1024 else { throw LiltletProblem("", "is larger than 64 KB") }
        let reader = try LiltletReader(data)
        guard let version = try reader.number("lilt") else { throw reader.fail("lilt", "is missing; write \"lilt\": \(Self.version)") }
        guard version == Double(Self.version) else {
            throw reader.fail("lilt", version > Double(Self.version) ? "is for a newer Lilt" : "must be \(Self.version)")
        }
        guard let id = try reader.text("id"), isID(id) else { throw reader.fail("id", "must be 1 to 40 small letters, digits and hyphens, such as world-clock") }
        let name = try reader.neededWords("name", most: 30)
        guard !taken.contains(name.lowercased()) else { throw reader.fail("name", "is taken by Lilt or macOS") }
        var run = try reader.has("run") && (try? reader.text("run")) == nil ? reader.texts("run", most: 20) : [try reader.text("run")].compactMap { $0 }
        guard let program = run.first else { throw reader.fail("run", "is missing; name the program in this folder") }
        run[0] = program.hasPrefix("./") ? String(program.dropFirst(2)) : program
        let steps = run[0].split(separator: "/", omittingEmptySubsequences: false)
        guard !run[0].isEmpty, !steps.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw reader.fail("run", "must be a program in this folder, such as \"clock\"; its first line can name another, as in #!/usr/bin/env python3")
        }
        guard run.allSatisfy({ !$0.contains("\0") && $0.utf8.count <= 1000 }) else { throw reader.fail("run", "has an argument that is too long") }
        var access = LiltletAccess()
        if let asked = try reader.object("access") {
            access = LiltletAccess(internet: try asked.flag("internet") ?? false, folders: try asked.texts("folders", most: 5), stays: try asked.flag("stays") ?? false)
            for (index, folder) in access.folders.enumerated() where !isReadable(folder) {
                throw asked.fail("folders[\(index)]", "must be a folder in the home folder, such as ~/Projects, and neither hidden nor in ~/Library")
            }
            reader.add(unknown: asked.leftOver())
        }
        let manifest = LiltletManifest(id: id, name: name, detail: try reader.neededWords("description", most: 120), author: try reader.words("author", most: 40),
                                       version: try reader.words("version", most: 12), symbol: try reader.symbol() ?? defaultSymbol, accent: try reader.color(), run: run, access: access)
        return (manifest, reader.leftOver())
    }

    public static func isID(_ id: String) -> Bool {
        (1...40).contains(id.utf8.count) && !id.hasPrefix("-") && !id.hasSuffix("-")
            && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// Not the whole home folder, and nothing where apps and tools keep keys and passwords.
    private static func isReadable(_ folder: String) -> Bool {
        guard folder.hasPrefix("~/"), folder.utf8.count <= 500 else { return false }
        let steps = folder.dropFirst(2).split(separator: "/", omittingEmptySubsequences: true)
        return !steps.isEmpty && steps[0].lowercased() != "library" && !steps.contains { $0.hasPrefix(".") }
            && !folder.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }
    }
}
