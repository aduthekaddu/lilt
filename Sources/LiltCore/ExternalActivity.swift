import Foundation

/// A live activity request from outside the app (the `lilt` CLI, scripts, other apps).
/// It travels as JSON in a distributed notification and is validated here, at the
/// boundary, before it becomes an `Activity`.
public struct ExternalActivityRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case upsert, end
        /// Shows a command (`lilt run`) for as long as `process` runs, and then how it ended.
        case run
    }

    public var action: Action
    public var id: String
    public var client: String?
    public var title: String?
    public var subtitle: String?
    public var symbol: String?
    public var progress: Double?
    /// Seconds from now to count down to.
    public var countdown: Double?
    public var accent: String?
    public var priority: String?
    /// Remove the activity automatically after this many seconds.
    public var expiresIn: Double?
    /// Briefly open the island to show this update.
    public var alert: Bool?
    /// The sender expects an `upsert` to find the activity, and is warned when it starts one.
    public var isUpdate: Bool?
    /// The process id of the command, for `run`.
    public var process: Int32?

    public init(action: Action, id: String, client: String? = nil, title: String? = nil, subtitle: String? = nil,
                symbol: String? = nil, progress: Double? = nil, countdown: Double? = nil, accent: String? = nil,
                priority: String? = nil, expiresIn: Double? = nil, alert: Bool? = nil, isUpdate: Bool? = nil,
                process: Int32? = nil) {
        self.action = action
        self.id = id
        self.client = client
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.progress = progress
        self.countdown = countdown
        self.accent = accent
        self.priority = priority
        self.expiresIn = expiresIn
        self.alert = alert
        self.isUpdate = isUpdate
        self.process = process
    }

    /// What an activity shows when it names no SF Symbol, or one macOS does not have.
    public static let defaultSymbol = "sparkles"

    public static let notificationName = "dev.lilt.activity"
    public static let payloadKey = "payload"

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case invalid(field: String, reason: String)

        public var description: String {
            switch self {
            case .invalid(let field, let reason): "\(field): \(reason)"
            }
        }
    }

    private static let identifierCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
    private static let symbolCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.")

    /// The namespaced ID the island uses, so external clients cannot replace built-in activities.
    public func activityID() throws -> ActivityID {
        try Self.check(identifier: id, field: "id")
        let clientName = client ?? "cli"
        try Self.check(identifier: clientName, field: "client")
        // ":" and "/" cannot appear in either part, so every (client, id) pair maps to one ID.
        return ActivityID("ext:\(clientName)/\(id)")
    }

    /// The most UTF-8 bytes a serialized request may have. A request is checked against it
    /// where it is written (`encoded()`) and where it is read (`decode(_:)`), so the sender
    /// refuses every payload the receiver would refuse for its size. That is the only refusal it
    /// can predict: the receiver may still refuse a valid request for its rate limits, its
    /// per-activity throttling or its capacity of 16 activities.
    public static let maximumPayloadBytes = 4096

    public static let maximumTitleLength = 80

    /// Lilt takes one update of an activity in this many seconds. More would only burn energy.
    public static let minimumUpdateInterval: TimeInterval = 0.05

    private static func check(payload text: String) throws {
        guard text.utf8.count <= maximumPayloadBytes else {
            throw ValidationError.invalid(field: "payload",
                                          reason: "larger than \(maximumPayloadBytes) bytes when encoded; shorten the title or subtitle")
        }
    }

    public func encoded() throws -> String { try Self.encode(self) }

    public static func decode(_ text: String) throws -> ExternalActivityRequest { try decode(ExternalActivityRequest.self, text) }

    /// The JSON a request travels as. `QuestionRequest` travels the same way.
    static func encode(_ request: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: try encoder.encode(request), as: UTF8.self)
        try check(payload: text)
        return text
    }

    static func decode<Request: Decodable>(_ type: Request.Type, _ text: String) throws -> Request {
        try check(payload: text)
        return try JSONDecoder().decode(type, from: Data(text.utf8))
    }

    /// Builds the activity for an `upsert` or a `run`, enforcing every limit.
    public func activity(now: Date) throws -> Activity {
        let id = try activityID()
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            throw ValidationError.invalid(field: "title", reason: "required")
        }
        guard title.count <= Self.maximumTitleLength else {
            throw ValidationError.invalid(field: "title", reason: "longer than \(Self.maximumTitleLength) characters")
        }
        let subtitle = self.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let subtitle, subtitle.count > 120 { throw ValidationError.invalid(field: "subtitle", reason: "longer than 120 characters") }

        let symbol = self.symbol ?? Self.defaultSymbol
        guard !symbol.isEmpty, symbol.count <= 64, symbol.unicodeScalars.allSatisfy(Self.symbolCharacters.contains) else {
            throw ValidationError.invalid(field: "symbol", reason: "not an SF Symbol name")
        }
        if let progress, !(progress.isFinite && (0...1).contains(progress)) {
            throw ValidationError.invalid(field: "progress", reason: "must be between 0 and 1")
        }
        if let countdown, !(countdown.isFinite && countdown > 0 && countdown <= 86_400) {
            throw ValidationError.invalid(field: "countdown", reason: "must be 1 second to 24 hours")
        }
        if let expiresIn, !(expiresIn.isFinite && expiresIn > 0 && expiresIn <= 86_400) {
            throw ValidationError.invalid(field: "expiresIn", reason: "must be 1 second to 24 hours")
        }
        var accentColor: ActivityColor?
        if let accent {
            guard let parsed = ActivityColor(hex: accent) else { throw ValidationError.invalid(field: "accent", reason: "use #RRGGBB") }
            accentColor = parsed
        }
        let priority: ActivityPriority
        switch self.priority ?? "active" {
        case "background": priority = .background
        case "ambient": priority = .ambient
        case "active": priority = .active
        case "urgent": priority = .urgent
        default: throw ValidationError.invalid(field: "priority", reason: "use background, ambient, active or urgent")
        }

        let content = GenericContent(title: title, subtitle: subtitle?.isEmpty == true ? nil : subtitle, symbol: symbol,
                                     progress: progress, countdownTo: countdown.map { now.addingTimeInterval($0) },
                                     accent: accentColor)
        return Activity(id: id, source: "external:\(client ?? "cli")", priority: priority, content: .generic(content),
                        startedAt: now, expiresAt: expiresIn.map { now.addingTimeInterval($0) })
    }

    private static func check(identifier: String, field: String) throws {
        guard !identifier.isEmpty, identifier.count <= 64,
              identifier.unicodeScalars.allSatisfy(identifierCharacters.contains) else {
            throw ValidationError.invalid(field: field, reason: "use 1-64 letters, digits, '-', '_' or '.'")
        }
    }
}
