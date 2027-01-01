import Foundation

/// Lilt's settings as a file: JSON a person can read, for another Mac or for a day on which a change went wrong.
///
/// Every setting has the name it is stored under. A name this version does not know stays in the file and changes nothing.
public struct SettingsBackup: Equatable, Sendable {
    public enum Value: Equatable, Sendable {
        case flag(Bool)
        case number(Double)
        case text(String)
        case list([String])
    }

    public enum Problem: Error, Equatable {
        /// Not JSON, or not from Lilt.
        case notLilt
        /// Written by a Lilt whose files this one cannot read.
        case tooNew
        /// The exported settings would be too large for Lilt to read back.
        case tooLarge
    }

    /// Counts up when an older Lilt could no longer make sense of a file.
    static let version = 1
    static let kind = "lilt-settings"
    /// Lilt reads and writes settings files up to this size, including the final newline.
    public static let mostBytes = 100_000

    /// The version of Lilt that wrote it.
    public var app: String
    public var settings: [String: Value]

    public init(app: String, settings: [String: Value]) {
        self.app = app
        self.settings = settings
    }

    private struct File: Codable {
        var kind: String
        var version: Int
        var app: String?
        var settings: [String: Value]
    }

    /// What tells a file of Lilt's from any other, read before the settings, whose form a later version may change.
    private struct Label: Decodable {
        var kind: String
        var version: Int
    }

    public init(data: Data) throws(Problem) {
        guard data.count <= Self.mostBytes else { throw .notLilt }
        let decoder = JSONDecoder()
        guard let label = try? decoder.decode(Label.self, from: data), label.kind == Self.kind, label.version > 0 else { throw .notLilt }
        guard label.version <= Self.version else { throw .tooNew }
        guard let file = try? decoder.decode(File.self, from: data) else { throw .notLilt }
        self.init(app: file.app ?? "", settings: file.settings)
    }

    /// The same settings always give the same file, so two of them can be compared.
    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(File(kind: Self.kind, version: Self.version, app: app, settings: settings)) + Data("\n".utf8)
        guard data.count <= Self.mostBytes else { throw Problem.tooLarge }
        return data
    }
}

extension SettingsBackup.Value: Codable {
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let text = try? value.decode(String.self) { self = .text(text) }
        else { self = .list(try value.decode([String].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .flag(let flag): try value.encode(flag)
        case .number(let number): try value.encode(number)
        case .text(let text): try value.encode(text)
        case .list(let list): try value.encode(list)
        }
    }
}
