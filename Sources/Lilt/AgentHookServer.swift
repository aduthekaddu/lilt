import Darwin
import Foundation
import LiltCore

/// Event-driven Unix domain socket server (`~/Library/Application Support/Lilt/lilt.sock`)
/// that receives hook JSON from `lilt hook` with zero idle CPU usage and holds blocking
/// connections open for interactive permission approvals in the notch.
final class AgentHookServer: @unchecked Sendable {
    private static let maxConnections = 32
    private static let maxPayloadBytes = AgentHookProtocol.maxPayloadBytes

    private let socketPath: String
    private let queue = DispatchQueue(label: "dev.lilt.agent-hook-server", qos: .userInitiated)
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    private final class Connection {
        let fd: Int32
        var buffer = Data()
        var readSource: DispatchSourceRead?
        var approvalRequestID: String?
        var closed = false

        init(fd: Int32) { self.fd = fd }
    }

    private var connections: [Int32: Connection] = [:]
    private var waitingApprovals: [String: Connection] = [:]

    var onEvent: ((AgentHookEvent, String?) -> Void)?
    var onDisconnect: ((String) -> Void)?

    init(socketPath: String = AgentHookInstaller.socketPath()) {
        self.socketPath = socketPath
    }

    deinit {
        stop()
    }

    func start() {
        queue.sync {
            guard listenFD < 0 else { return }
            let dir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            unlink(socketPath)

            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            setNonBlocking(fd)

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(socketPath.utf8)
            let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
            guard pathBytes.count <= maxLen else {
                close(fd)
                return
            }
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen + 1) { dst in
                    for (i, byte) in pathBytes.enumerated() { dst[i] = CChar(bitPattern: byte) }
                    dst[pathBytes.count] = 0
                }
            }

            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0 else {
                close(fd)
                return
            }
            chmod(socketPath, 0o600)
            guard listen(fd, 16) == 0 else {
                close(fd)
                unlink(socketPath)
                return
            }

            listenFD = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptClients() }
            source.setCancelHandler { close(fd) }
            acceptSource = source
            source.resume()
        }
    }

    func stop() {
        queue.sync {
            acceptSource?.cancel()
            acceptSource = nil
            listenFD = -1

            let active = Array(connections.values)
            connections.removeAll()
            waitingApprovals.removeAll()
            for conn in active {
                closeConnection(conn)
            }
            unlink(socketPath)
        }
    }

    /// Sends a formatted approval decision back to the blocked `lilt hook` client and closes it.
    func reply(requestID: String, data: Data) {
        queue.async { [weak self] in
            guard let self, let conn = self.waitingApprovals.removeValue(forKey: requestID) else { return }
            self.writeAll(data, to: conn.fd)
            self.closeConnection(conn)
        }
    }

    // MARK: - Socket I/O

    private func acceptClients() {
        while listenFD >= 0 {
            var clientAddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &len)
                }
            }
            guard clientFD >= 0 else { break }
            if connections.count >= Self.maxConnections {
                close(clientFD)
                continue
            }
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            setNonBlocking(clientFD)

            let conn = Connection(fd: clientFD)
            connections[clientFD] = conn
            let reader = DispatchSource.makeReadSource(fileDescriptor: clientFD, queue: queue)
            reader.setEventHandler { [weak self] in self?.readFrom(conn) }
            reader.setCancelHandler { close(clientFD) }
            conn.readSource = reader
            reader.resume()
        }
    }

    private func readFrom(_ conn: Connection) {
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(conn.fd, &chunk, chunk.count)
            if n > 0 {
                if conn.approvalRequestID != nil { continue }
                if conn.buffer.count + n > Self.maxPayloadBytes {
                    closeConnection(conn)
                    return
                }
                conn.buffer.append(contentsOf: chunk[0..<n])
                if conn.buffer.contains(0x0A), let event = AgentHookProtocol.parse(data: conn.buffer) {
                    dispatchParsed(event, from: conn)
                    return
                }
            } else if n == 0 {
                if let requestID = conn.approvalRequestID {
                    waitingApprovals.removeValue(forKey: requestID)
                    closeConnection(conn)
                    let callback = onDisconnect
                    DispatchQueue.main.async { callback?(requestID) }
                } else {
                    if let event = AgentHookProtocol.parse(data: conn.buffer), !event.isBlocking {
                        dispatchParsed(event, from: conn)
                    } else {
                        closeConnection(conn)
                    }
                }
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                if let requestID = conn.approvalRequestID {
                    waitingApprovals.removeValue(forKey: requestID)
                    let callback = onDisconnect
                    DispatchQueue.main.async { callback?(requestID) }
                }
                closeConnection(conn)
                return
            }
        }
    }

    private func dispatchParsed(_ event: AgentHookEvent, from conn: Connection) {
        let callback = onEvent
        if event.isBlocking {
            let requestID = UUID().uuidString
            conn.approvalRequestID = requestID
            waitingApprovals[requestID] = conn
            DispatchQueue.main.async { callback?(event, requestID) }
        } else {
            writeAll(Data("{\"ok\":true}\n".utf8), to: conn.fd)
            closeConnection(conn)
            DispatchQueue.main.async { callback?(event, nil) }
        }
    }

    private func closeConnection(_ conn: Connection) {
        guard !conn.closed else { return }
        conn.closed = true
        connections.removeValue(forKey: conn.fd)
        if let req = conn.approvalRequestID {
            waitingApprovals.removeValue(forKey: req)
        }
        if let source = conn.readSource {
            conn.readSource = nil
            source.cancel()
        } else {
            close(conn.fd)
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n > 0 { sent += n }
                else if errno == EINTR { continue }
                else { break }
            }
        }
    }

    private func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }
}
