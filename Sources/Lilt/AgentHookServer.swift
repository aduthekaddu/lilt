import Foundation
import LiltCore

/// Takes the messages of `lilt hook`. A connection whose agent waits for an answer stays open until
/// `reply`, or until the agent stops waiting.
final class AgentHookServer: @unchecked Sendable {
    private static let maximumConnections = 64

    private let path: String
    private let queue = DispatchQueue(label: "dev.lilt.agent-hooks", qos: .userInitiated)
    private var listener: DispatchSourceRead?
    /// The file this server made. Another Lilt may have put its own in the same place since.
    private var file: ino_t?
    private var connections: [ObjectIdentifier: Connection] = [:]
    /// The sessions with words from the user that wait for their next hook. Every other hook gets its answer at once: none.
    private var held: Set<AgentSessionKey> = []

    /// The main queue reports each hook and the fate of its reply.
    var onEvent: ((AgentHookEvent, String?) -> Void)?
    var onReply: (@MainActor @Sendable (AgentLedgerEvent) -> Void)?

    private final class Connection {
        let descriptor: Int32
        let source: DispatchSourceRead
        var received = Data()
        var request: String?

        init(_ descriptor: Int32, queue: DispatchQueue) {
            self.descriptor = descriptor
            source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setCancelHandler { Darwin.close(descriptor) }
        }
    }

    init(path: String = AgentHookInstaller.socketPath()) { self.path = path }

    // Nothing else can use the server any more, and the last one to let go may be `queue` itself.
    deinit { shutDown() }

    func start() {
        queue.sync {
            guard listener == nil, let descriptor = LocalSocket.listen(path) else { return }
            file = Self.inode(path)
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in
                while let client = LocalSocket.accept(descriptor) { self?.open(client) }
            }
            source.setCancelHandler { Darwin.close(descriptor) }
            listener = source
            source.resume()
        }
    }

    func stop() { queue.sync { shutDown() } }

    /// Whether the socket is open, and still the one at `path`.
    var isListening: Bool { queue.sync { listener != nil && file == Self.inode(path) } }

    private func shutDown() {
        guard let listener else { return }
        listener.cancel()
        self.listener = nil
        for connection in connections.values { connection.source.cancel() }
        connections = [:]
        if let file, Self.inode(path) == file { unlink(path) }
    }

    /// Hands the answer to the agent that waits for it. Nothing in `data` means that Lilt gives none.
    func reply(_ request: String, _ data: Data) {
        queue.async { [self] in
            guard let connection = connections.values.first(where: { $0.request == request }) else { return }
            let sent = LocalSocket.write(data, to: connection.descriptor)
            DispatchQueue.main.async { [onReply] in onReply?(sent ? .delivered(request) : .requestGone(request)) }
            close(connection)
        }
    }

    func hold(_ sessions: Set<AgentSessionKey>) { queue.async { [self] in held = sessions } }

    private func open(_ descriptor: Int32) {
        guard connections.count < Self.maximumConnections else { return _ = Darwin.close(descriptor) }
        let connection = Connection(descriptor, queue: queue)
        connections[ObjectIdentifier(connection)] = connection
        connection.source.setEventHandler { [weak self, weak connection] in
            if let connection { self?.read(connection) }
        }
        connection.source.resume()
    }

    private func close(_ connection: Connection) {
        connections[ObjectIdentifier(connection)] = nil
        connection.source.cancel()
    }

    private func read(_ connection: Connection) {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(connection.descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN { return }
            if count <= 0 {
                if let request = connection.request {
                    DispatchQueue.main.async { [onReply] in onReply?(.requestGone(request)) }
                    close(connection)
                } else {
                    take(connection)
                }
                return
            }
            // It has said all it had to say, and only its end matters now. Others get their turn first.
            if connection.request != nil { return }
            connection.received.append(contentsOf: chunk[0..<count])
            if chunk[0..<count].contains(0x0A) || connection.received.count > AgentHookProtocol.maximumBytes { return take(connection) }
        }
    }

    /// Reads the message. The agent goes on at once unless it asked something, or the user has something to tell it.
    private func take(_ connection: Connection) {
        let event = AgentHookProtocol.parse(data: connection.received)
        connection.received = Data()
        if let event, event.isBlocking || event.canCarryWords && held.contains(event.key) { connection.request = UUID().uuidString } else { close(connection) }
        if let event { DispatchQueue.main.async { [onEvent, request = connection.request] in onEvent?(event, request) } }
    }

    private static func inode(_ path: String) -> ino_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }
}
