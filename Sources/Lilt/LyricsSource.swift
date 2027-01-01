import CryptoKit
import Foundation
import LiltCore

/// Looks up the words of the song that plays, when the user has the lyrics drawer open and has allowed it.
/// `LyricsSession` decides when; this asks the server, or the files of earlier answers.
@MainActor
final class LyricsSource {
    private var session = LyricsSession()
    private var task: Task<Void, Never>?
    private let look: @Sendable (LyricsQuery) async -> LyricsResult
    /// The drawer shows something else now.
    var onChange: ((LyricsDrawer) -> Void)?

    var drawer: LyricsDrawer { session.drawer }

    init(look: @escaping @Sendable (LyricsQuery) async -> LyricsResult) {
        self.look = look
    }

    func handle(_ input: LyricsSession.Input) {
        let before = session.drawer
        for action in session.handle(input) {
            switch action {
            case .cancel:
                task?.cancel()
                task = nil
            case .look(let query):
                task = Task { [look] in
                    let result = await look(query)
                    guard !Task.isCancelled else { return }
                    self.handle(.found(result, for: query))
                }
            }
        }
        if session.drawer != before { onChange?(session.drawer) }
    }
}

/// Asks a server with the API of lrclib.net, and keeps its answers in files, so a song is asked about once.
struct LyricsLibrary: Sendable {
    let server: URL
    let folder: URL
    let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let defaultServer = "https://lrclib.net"
    /// A search gives twenty records, and each has the words three times over. The largest seen was 1.7 MB.
    private static let maximumBytes = 8 << 20
    private static let maximumFiles = 300

    init(server: URL, folder: URL = Self.folder, load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = Self.fetch) {
        self.server = server
        self.folder = folder
        self.load = load
    }

    private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "dev.lilt.Lilt")/lyrics", isDirectory: true)
    }

    /// No cookies, and nothing on the disk but the files above.
    private static let network = URLSession(configuration: .ephemeral)
    private static let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await network.data(for: $0) }

    func look(_ query: LyricsQuery) async -> LyricsResult {
        // Another server may have other words.
        let file = folder.appendingPathComponent(SHA256.hash(data: Data("\(server.absoluteString)\n\(query.key)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".json")
        if let kept = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(LyricsRecord.self, from: $0) }) { return kept.result }
        do {
            guard let (record, isFinal) = try await ask(query) else { return .unknown }
            if isFinal, record.result != .unknown { keep(record, in: file) }
            return record.result
        } catch {
            return .failed
        }
    }

    /// First the record of this very recording, then any of the same song that is as long. The first one's words
    /// without times are better than none. They are final only if the server knows of no better ones.
    private func ask(_ query: LyricsQuery) async throws -> (record: LyricsRecord, isFinal: Bool)? {
        var exact: LyricsRecord?
        // 400 is how it says that it wants to know more than the player told. The search needs less.
        if let url = query.recordURL(on: server), let data = try await answer(url, isUnknown: [400, 404]) {
            let record = try JSONDecoder().decode(LyricsRecord.self, from: data)
            switch record.result {
            case .synced, .instrumental: return (record, true)
            case .plain: exact = record
            case .unknown, .failed: break
            }
        }
        // The server asks for a moment between two requests.
        try await Task.sleep(for: .milliseconds(300))
        do {
            guard let url = query.searchURL(on: server), let data = try await answer(url, isUnknown: [404]) else { return exact.map { ($0, true) } }
            let found = LyricsRecord.best(of: try JSONDecoder().decode([LyricsRecord].self, from: data), for: query)
            if let found, case .synced = found.result { return (found, true) }
            return (exact ?? found).map { ($0, true) }
        } catch {
            guard let exact, !Task.isCancelled else { throw error }
            return (exact, false)
        }
    }

    /// Nil when the server does not know the song, which it says with one of these codes.
    private func answer(_ url: URL, isUnknown: Set<Int>) async throws -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Lilt/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await load(request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200 where data.count <= Self.maximumBytes: return data
        case let code? where isUnknown.contains(code): return nil
        default: throw URLError(.badServerResponse)
        }
    }

    /// The newest files stay.
    private func keep(_ record: LyricsRecord, in file: URL) {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        var record = record
        if record.hasWordSync != true { record.lyricsfile = nil }
        try? JSONEncoder().encode(record).write(to: file, options: .atomic)
        guard let all = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]),
              all.count > Self.maximumFiles else { return }
        let dated = all.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (old, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(all.count - Self.maximumFiles) { try? files.removeItem(at: old) }
    }
}
