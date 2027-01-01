import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One of those that are asked. Each answers near almost everybody, and is asked by number, so a slow name server does not count.
struct Server: Equatable, Sendable {
    var name: String
    var address: String

    static let all = [Server(name: "Cloudflare", address: "1.1.1.1"), Server(name: "Google", address: "8.8.8.8"), Server(name: "Quad9", address: "9.9.9.9")]

    /// Seconds until it takes a connection, which is one trip there and back. The connection is closed again at once and
    /// nothing is sent. Nil when none is made in time.
    func delay(within limit: Double) -> Double? {
        var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_UNSPEC
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        // On a network with IPv6 alone this gives the address through which the number is reached there.
        guard getaddrinfo(address, "443", &hints, &found) == 0, let place = found else { return nil }
        defer { freeaddrinfo(found) }
        let socket = socket(place.pointee.ai_family, place.pointee.ai_socktype, place.pointee.ai_protocol)
        guard socket >= 0 else { return nil }
        defer { close(socket) }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        let start = DispatchTime.now().uptimeNanoseconds
        guard connect(socket, place.pointee.ai_addr, place.pointee.ai_addrlen) == 0 || errno == EINPROGRESS else { return nil }
        var wait = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
        guard poll(&wait, 1, Int32(limit * 1000)) == 1 else { return nil }
        let end = DispatchTime.now().uptimeNanoseconds
        var problem: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(socket, SOL_SOCKET, SO_ERROR, &problem, &size) == 0, problem == 0 else { return nil }
        return Double(end - start) / 1e9
    }
}
