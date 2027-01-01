import Darwin
import Foundation

/// The few calls both ends of Lilt's socket need.
public enum LocalSocket {
    /// Connects to a socket that another process of this user listens on.
    public static func connect(_ path: String) -> Int32? {
        guard var address = address(path), let descriptor = make() else { return nil }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0, isOwn(descriptor) else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Listens on `path`, which only this user can then reach.
    public static func listen(_ path: String) -> Int32? {
        guard var address = address(path), let descriptor = make() else { return nil }
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        unlink(path)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0, chmod(path, 0o600) == 0, Darwin.listen(descriptor, 32) == 0 else {
            close(descriptor)
            return nil
        }
        doNotBlock(descriptor)
        return descriptor
    }

    /// The next process that connected, if it belongs to this user.
    public static func accept(_ listener: Int32) -> Int32? {
        while true {
            let descriptor = Darwin.accept(listener, nil, nil)
            if descriptor < 0 { return nil }
            guard isOwn(descriptor) else {
                close(descriptor)
                continue
            }
            withoutPipeSignal(descriptor)
            doNotBlock(descriptor)
            return descriptor
        }
    }

    /// Whether the process at the other end belongs to this user.
    private static func isOwn(_ descriptor: Int32) -> Bool {
        var user: uid_t = 0, group: gid_t = 0
        return getpeereid(descriptor, &user, &group) == 0 && user == geteuid()
    }

    /// Returns false when the other end went away or did not take it all in two seconds.
    @discardableResult
    public static func write(_ data: Data, to descriptor: Int32) -> Bool {
        // A blocking socket would wait inside the kernel, where the limit below means nothing.
        let flags = fcntl(descriptor, F_GETFL)
        doNotBlock(descriptor)
        defer { _ = fcntl(descriptor, F_SETFL, flags) }
        let end = DispatchTime.now() + .seconds(2)
        return data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let count = Darwin.write(descriptor, raw.baseAddress! + sent, raw.count - sent)
                if count > 0 { sent += count; continue }
                if errno == EINTR { continue }
                guard errno == EAGAIN else { return false }
                let now = DispatchTime.now()
                guard now < end else { return false }
                var ready = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                if poll(&ready, 1, Int32((end.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000) + 1) < 0, errno != EINTR { return false }
            }
            return true
        }
    }

    /// Everything until the other end closes.
    /// - Parameter limit: How many seconds to wait at most. Nothing comes back when the other end takes longer.
    public static func readToEnd(_ descriptor: Int32, within limit: Double? = nil) -> Data {
        var all = Data(), chunk = [UInt8](repeating: 0, count: 16_384)
        let end = limit.map { DispatchTime.now() + $0 }
        while true {
            if let end {
                let now = DispatchTime.now()
                var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                let count = now < end ? poll(&ready, 1, Int32((end.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000) + 1) : 0
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return Data() }
            }
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count > 0 { all.append(contentsOf: chunk[0..<count]) } else if count == 0 || errno != EINTR { return all }
        }
    }

    private static func make() -> Int32? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        withoutPipeSignal(descriptor)
        return descriptor
    }

    private static func withoutPipeSignal(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func doNotBlock(_ descriptor: Int32) { _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) }

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
}
