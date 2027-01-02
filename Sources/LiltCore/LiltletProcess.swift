import Darwin
import Foundation
import LiltletKit

/// The program of one Liltlet, behind its fence. Lilt and the program hold the two ends of a Unix socket that has no
/// name, so nobody else can connect to it. The program has its end as its standard input and output.
///
/// All reading and writing is on a queue of its own. However slow or loud the program is, the island does not wait for it.
public final class LiltletProcess: @unchecked Sendable {
    public enum Report: Equatable, Sendable {
        case said(LiltletMessage)
        /// Names in what it said that Lilt does not know, for the one who writes it.
        case passedOver([String])
        case broke(LiltletFailure)
        /// Always the last one.
        case ended(ProcessEnd, lastWords: String?)
    }

    public let pid: pid_t
    private let access: LiltletAccess
    private let namesUnknown: Bool
    /// A name that only this program's fence knows. See `LiltletFence.mark`.
    private let mark = "dev.lilt.liltlet.\(UUID().uuidString)"
    private let queue: DispatchQueue
    private let report: @Sendable (Report) -> Void
    private let talk: HeldReader
    private let complaints: HeldReader
    private var watch: ProcessWatch?
    private var stream = LiltletStream()
    /// The end of what it wrote to its standard error.
    private var lastComplaints = Data()
    private var isOver = false
    /// How long a program has between being asked to stop and being made to.
    private static let stopsWithin = 2.0

    /// Starts the program and tells it `first`. `report` is called on the main queue.
    ///
    /// When the user has `moreProcesses` more than now, it can start no other. macOS has no limit for one program and those that it starts.
    public init(_ fence: LiltletFence, environment: [String: String], first: LiltletEvent, namesUnknown: Bool = false, moreProcesses: Int = 400, report: @escaping @Sendable (Report) -> Void) throws(LiltletProblem) {
        let name = fence.manifest.run[0], program = fence.code.appendingPathComponent(name).path, files = FileManager.default
        guard files.isExecutableFile(atPath: LiltletFence.sandbox) else { throw LiltletProblem("", "This macOS has no sandbox to keep it in.") }
        guard files.isExecutableFile(atPath: program) else {
            throw LiltletProblem("", files.fileExists(atPath: program) ? "\(name) is not marked as a program. chmod +x does that." : "\(name) is not in its folder.")
        }
        do {
            try files.createDirectory(at: fence.data.appendingPathComponent("tmp"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw LiltletProblem("", "Its folder for files could not be made.") }

        var ends: [Int32] = [-1, -1], errors: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw LiltletProblem("", "Lilt has too many files open.") }
        guard pipe(&errors) == 0 else {
            ends.forEach { close($0) }
            throw LiltletProblem("", "Lilt has too many files open.")
        }
        var fence = fence
        fence.mostProcesses = Self.processes().count + moreProcesses
        fence.mark = mark
        let started = Self.spawn(fence.command, environment: environment, folder: fence.code.path, talk: ends[1], errors: errors[1])
        close(ends[1])
        close(errors[1])
        guard let started else {
            close(ends[0])
            close(errors[0])
            throw LiltletProblem("", "macOS did not start it.")
        }
        var on: Int32 = 1
        setsockopt(ends[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        (pid, access, self.namesUnknown, self.report) = (started, fence.manifest.access, namesUnknown, report)
        queue = DispatchQueue(label: "dev.lilt.liltlet.\(fence.manifest.id)", qos: .userInitiated)
        talk = HeldReader(ends[0], queue: queue)
        complaints = HeldReader(errors[0], queue: queue)
        talk.start { [weak self] in self?.listen() }
        complaints.start { [weak self] in self?.hearComplaints() }
        // It is suspended until now, so it cannot end before anybody watches.
        watch = ProcessWatch(pid) { [self] end in queue.async { self.ended(end) } }
        tell(first)
        if watch == nil {
            endAll()
            queue.async { self.ended(.signaled(SIGKILL)) }
        }
        Darwin.kill(pid, SIGCONT)
    }

    public func tell(_ event: LiltletEvent) {
        queue.async { [self] in
            // One that does not read misses it. The ledger notices that it does not answer.
            if !isOver { LocalSocket.write(event.line, to: talk.descriptor) }
        }
    }

    /// Asks it to stop, and makes it a little later. `ended` says when it has.
    public func stop() {
        queue.async { [self] in
            guard !isOver else { return }
            shutdown(talk.descriptor, SHUT_WR)
            Darwin.kill(-pid, SIGTERM)
            queue.asyncAfter(deadline: .now() + Self.stopsWithin) { [self] in if !isOver { endAll() } }
        }
    }

    /// Ends it at once, for when Lilt itself is about to end.
    public func kill() { queue.sync { if !isOver { endAll() } } }

    // MARK: - On its queue

    private func send(_ one: Report) { DispatchQueue.main.async { [report] in report(one) } }

    private func listen() {
        guard let bytes = talk.read() else { return }
        // It closed its output. The kernel says when it ends.
        if bytes.isEmpty { talk.hold() } else { take(bytes) }
    }

    private func take(_ bytes: Data) {
        let (lines, next) = stream.take(bytes, now: Date())
        // A card takes the place of the one before it, so only the last of many has to be drawn. Each is read, or a mistake would go unnoticed.
        var news: [LiltletMessage] = []
        for line in lines {
            do throws(LiltletProblem) {
                let (message, unknown) = try LiltletMessage.readAll(line, access: access)
                if namesUnknown, !unknown.isEmpty { send(.passedOver(unknown)) }
                if case .card = message, case .card? = news.last { news.removeLast() }
                news.append(message)
            } catch {
                news.forEach { send(.said($0)) }
                talk.hold()
                return send(.broke(.unreadable(error)))
            }
        }
        news.forEach { send(.said($0)) }
        switch next {
        case .readOn: break
        case .pause(let seconds): talk.hold(for: seconds)
        case .fail(let failure):
            talk.hold()
            send(.broke(failure))
        }
    }

    private func hearComplaints() {
        guard let bytes = complaints.read() else { return }
        if bytes.isEmpty { return complaints.hold() }
        keep(bytes)
        // A log without end costs Lilt next to nothing.
        complaints.hold(for: 0.02)
    }

    private func keep(_ bytes: Data) { lastComplaints = Data((lastComplaints + bytes).suffix(4096)) }

    private func ended(_ end: ProcessEnd) {
        guard !isOver else { return }
        // What it wrote just before it ended.
        for _ in 0..<16 {
            guard let bytes = talk.read(), !bytes.isEmpty else { break }
            take(bytes)
        }
        for _ in 0..<16 {
            guard let bytes = complaints.read(), !bytes.isEmpty else { break }
            keep(bytes)
        }
        isOver = true
        // What it started and left behind goes with it. Until it is waited for, its number belongs to nobody else.
        endAll()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        talk.end()
        complaints.end()
        watch = nil
        let words = LineOutput.lastLine(of: LineOutput.plain(String(decoding: lastComplaints, as: UTF8.self)))
        send(.ended(end, lastWords: words.flatMap { LiltletText.clean($0, most: 120) }))
    }

    /// Ends the program and whatever it started, also what has left its process group. No process gets out of a sandbox, so
    /// whatever is behind this program's fence comes from it.
    private func endAll() {
        // First all of it stands still, so none of them starts another or complains of the ones it loses.
        Darwin.kill(-pid, SIGSTOP)
        defer { Darwin.kill(-pid, SIGKILL) }
        // One that starts others as fast as it can has a few new ones after each look.
        for _ in 0..<20 {
            let left = Self.processes().filter { $0 != pid && isBehindTheFence($0) }
            if left.isEmpty { break }
            left.forEach { Darwin.kill($0, SIGSTOP) }
            left.forEach { Darwin.kill($0, SIGKILL) }
        }
    }

    private func isBehindTheFence(_ other: pid_t) -> Bool {
        // The function takes what it checks as C passes the open end of a list of arguments: the fourth on Intel, and on Apple silicon on the stack, where a ninth goes.
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32, UnsafePointer<CChar>?, Int, Int, Int, Int, UnsafePointer<CChar>?) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else { return false }
        let check = unsafeBitCast(symbol, to: Check.self)
        // It answers 1 for no. The type is the name of a service, and the flag keeps the question out of the system's log.
        func mayAsk(_ name: String) -> Bool { name.withCString { check(other, "mach-lookup", 2 | 0x4000_0000, $0, 0, 0, 0, 0, $0) } == 0 }
        // In no sandbox it may ask for any name, and in another one perhaps too.
        return check(other, nil, 0, nil, 0, 0, 0, 0, nil) == 1 && mayAsk(mark) && !mayAsk(mark + ".other")
    }

    /// Those of this user.
    private static func processes() -> [pid_t] {
        let room = Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)) / MemoryLayout<pid_t>.size
        var pids = [pid_t](repeating: 0, count: max(0, room) + 64)
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(bytes) / MemoryLayout<pid_t>.size)).filter { $0 > 0 }
    }

    // MARK: - Starting

    /// Starts `command` suspended, in a process group of its own, with nothing of Lilt's open in it.
    ///
    /// macOS gives a program that an app starts the permissions of that app, such as Accessibility. A Liltlet must not
    /// have Lilt's, so it is made responsible for itself. The call is not in the SDK; browsers and debuggers use it for
    /// the same reason. Without it nothing starts.
    private static func spawn(_ command: [String], environment: [String: String], folder: String, talk: Int32, errors: Int32) -> pid_t? {
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return nil }
        let disclaim = unsafeBitCast(symbol, to: Disclaim.self)
        var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&files) == 0, posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer {
            posix_spawn_file_actions_destroy(&files)
            posix_spawnattr_destroy(&attributes)
        }
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_START_SUSPENDED
        guard posix_spawnattr_setflags(&attributes, Int16(flags)) == 0, posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &all) == 0, posix_spawnattr_setsigmask(&attributes, &none) == 0,
              // Whatever it does comes after the island and the apps in front.
              posix_spawnattr_set_qos_class_np(&attributes, QOS_CLASS_UTILITY) == 0, disclaim(&attributes, 1) == 0,
              posix_spawn_file_actions_adddup2(&files, talk, 0) == 0, posix_spawn_file_actions_adddup2(&files, talk, 1) == 0,
              posix_spawn_file_actions_adddup2(&files, errors, 2) == 0, posix_spawn_file_actions_addchdir_np(&files, folder) == 0 else { return nil }
        let arguments = command.map { strdup($0) } + [nil], values = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + values).forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, command[0], &files, &attributes, arguments, values) == 0 ? pid : nil
    }
}

/// Hears when there is something to read, and can be held back. The other end then fills up and waits. Everything here is on `queue`.
private final class HeldReader: @unchecked Sendable {
    let descriptor: Int32
    private let queue: DispatchQueue
    private let source: DispatchSourceRead
    /// The hold that is on now. A later one takes its place, and then the earlier one's end does nothing.
    private var hold = 0
    private var isHeld = false
    private var isOver = false

    init(_ descriptor: Int32, queue: DispatchQueue) {
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        (self.descriptor, self.queue) = (descriptor, queue)
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setCancelHandler { close(descriptor) }
    }

    func start(_ hear: @escaping () -> Void) {
        source.setEventHandler(handler: hear)
        source.resume()
    }

    /// Nil when there is nothing now, and empty when nothing will come any more.
    func read() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 32_768)
        while true {
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count < 0, errno == EINTR { continue }
            return count < 0 ? nil : Data(bytes[0..<count])
        }
    }

    /// For so long, or for good.
    func hold(for seconds: Double? = nil) {
        hold += 1
        if !isHeld { source.suspend() }
        isHeld = true
        guard let seconds else { return }
        queue.asyncAfter(deadline: .now() + seconds) { [self, hold] in if hold == self.hold { goOn() } }
    }

    private func goOn() {
        guard isHeld, !isOver else { return }
        isHeld = false
        source.resume()
    }

    /// A source that is held back cannot be cancelled.
    func end() {
        goOn()
        isOver = true
        source.cancel()
    }
}
