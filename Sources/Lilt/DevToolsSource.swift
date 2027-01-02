import AppKit
import Darwin
import Foundation
import LiltCore
import Observation

/// A single on-demand snapshot of local listening servers and configured SSH hosts.
struct DevToolsSnapshot: Equatable, Sendable {
    var ports: [LocalPortEntry]
    var sshHosts: [SSHHostEntry]

    static let empty = DevToolsSnapshot(ports: [], sshHosts: [])
}

/// Reads listening TCP ports owned by the current user and parses `~/.ssh/config`.
/// Does nothing on its own: `DevToolsMonitor` asks only when the Dev Tools drawer opens or refreshes.
actor DevToolsProbe {
    private static let lsofPath = "/usr/sbin/lsof"
    private static let lsofTimeoutSeconds: Double = 3.0
    private static let maxSSHConfigBytes = 256 * 1024

    func snapshot() async -> DevToolsSnapshot {
        let ports = await readListeningPorts()
        if Task.isCancelled { return .empty }
        let hosts = readSSHHosts()
        return DevToolsSnapshot(ports: ports, sshHosts: hosts)
    }

    func readListeningPorts() async -> [LocalPortEntry] {
        guard FileManager.default.isExecutableFile(atPath: Self.lsofPath) else { return [] }
        let uid = String(getuid())
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let output = await runCommand(
            executablePath: Self.lsofPath,
            arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-u", uid, "-F", "pcn"],
            timeoutSeconds: Self.lsofTimeoutSeconds
        ) else {
            return []
        }
        return LocalPortParser.parseLsof(output, excludingPID: ownPID)
    }

    func readSSHHosts(sshDirectory: URL? = nil) -> [SSHHostEntry] {
        let fileManager = FileManager.default
        let sshDir = sshDirectory ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        let configURL = sshDir.appendingPathComponent("config")
        guard let rootText = Self.readSmallUTF8File(at: configURL) else { return [] }
        return SSHConfigParser.parse(rootText) { pattern in
            Self.resolveSSHInclude(pattern: pattern, relativeTo: sshDir)
        }
    }

    private static func resolveSSHInclude(pattern: String, relativeTo sshDir: URL) -> [(key: String, contents: String)] {
        let expanded: String
        if pattern == "~" {
            expanded = FileManager.default.homeDirectoryForCurrentUser.path
        } else if pattern.hasPrefix("~/") {
            expanded = FileManager.default.homeDirectoryForCurrentUser.path + String(pattern.dropFirst())
        } else if pattern.hasPrefix("/") {
            expanded = pattern
        } else {
            expanded = sshDir.appendingPathComponent(pattern).path
        }

        let matchedURLs = expandGlob(pathPattern: expanded)
        var results: [(key: String, contents: String)] = []
        for url in matchedURLs {
            let key = url.standardizedFileURL.resolvingSymlinksInPath().path
            if let contents = readSmallUTF8File(at: url) {
                results.append((key: key, contents: contents))
            }
        }
        return results
    }

    private static func expandGlob(pathPattern: String) -> [URL] {
        let fileManager = FileManager.default
        if !pathPattern.contains("*") && !pathPattern.contains("?") {
            let url = URL(fileURLWithPath: pathPattern)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return [] }
            return [url]
        }

        let components = (pathPattern as NSString).pathComponents
        guard let first = components.first else { return [] }
        var frontier: [URL] = [first == "/" ? URL(fileURLWithPath: "/", isDirectory: true) : URL(fileURLWithPath: first)]
        let rest = components.dropFirst().filter { $0 != "/" }

        for segment in rest {
            var next: [URL] = []
            let isWild = segment.contains("*") || segment.contains("?")
            for base in frontier {
                if !isWild {
                    let child = base.appendingPathComponent(segment)
                    if fileManager.fileExists(atPath: child.path) { next.append(child) }
                } else if let entries = try? fileManager.contentsOfDirectory(atPath: base.path) {
                    for entry in entries.sorted() where !entry.hasPrefix(".") || segment.hasPrefix(".") {
                        if fnmatch(segment, entry, 0) == 0 {
                            next.append(base.appendingPathComponent(entry))
                        }
                    }
                }
            }
            frontier = next
            if frontier.isEmpty { break }
        }

        return frontier.filter { url in
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
    }

    private static func readSmallUTF8File(at url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue <= maxSSHConfigBytes,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Runs a short-lived CLI process off the cooperative pool with strict timeout and cancellation termination.
    private func runCommand(executablePath: String, arguments: [String], timeoutSeconds: Double) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var finished = false
            var process: Process?
        }
        let box = Box()
        box.process = process

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                func finish(_ result: String?) {
                    box.lock.lock()
                    let already = box.finished
                    box.finished = true
                    box.lock.unlock()
                    if !already { continuation.resume(returning: result) }
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try process.run()
                    } catch {
                        finish(nil)
                        return
                    }

                    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                    timer.schedule(deadline: .now() + timeoutSeconds)
                    timer.setEventHandler {
                        if process.isRunning { process.terminate() }
                    }
                    timer.resume()

                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()

                    // `lsof` exits 1 when zero sockets match; empty output is still valid.
                    if process.terminationReason == .uncaughtSignal {
                        finish(nil)
                    } else {
                        finish(String(data: data, encoding: .utf8) ?? "")
                    }
                }
            }
        } onCancel: {
            box.lock.lock()
            let running = box.process
            box.lock.unlock()
            if let running, running.isRunning { running.terminate() }
        }
    }
}

/// Launches an SSH host alias inside the user's running or preferred macOS terminal app without Automation prompts.
@MainActor
enum TerminalLauncher {
    static func openSSH(_ host: SSHHostEntry, preferredBundleID: String? = nil) async -> Bool {
        guard SSHConfigParser.isSafeConcreteAlias(host.alias) else { return false }
        let workspace = NSWorkspace.shared
        var installedURLs: [String: URL] = [:]
        for app in TerminalApp.known {
            if let url = workspace.urlForApplication(withBundleIdentifier: app.bundleID) {
                installedURLs[app.bundleID] = url
            }
        }
        let running = Set(workspace.runningApplications.compactMap(\.bundleIdentifier))
        let chosen = TerminalApp.pick(preferred: preferredBundleID, open: running, installed: Set(installedURLs.keys))
        guard let appURL = installedURLs[chosen.bundleID] ?? installedURLs[TerminalApp.terminal.bundleID] else {
            return false
        }

        if case .bundleBinary(let executable, let prefix) = chosen.launchStyle {
            let binaryURL = appURL.appendingPathComponent("Contents/MacOS/\(executable)")
            if FileManager.default.isExecutableFile(atPath: binaryURL.path) {
                let process = Process()
                process.executableURL = binaryURL
                process.arguments = prefix + ["/usr/bin/ssh", "--", host.alias]
                if (try? process.run()) != nil {
                    return true
                }
            }
        }

        guard let script = TerminalApp.sshCommandScript(for: host.alias) else { return false }
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lilt-ssh-\(UUID().uuidString).command")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            return false
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await workspace.open([scriptURL], withApplicationAt: appURL, configuration: config)
            return true
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            return false
        }
    }
}

/// On-demand state for the open Dev Tools drawer. Zero polling and zero background work while the drawer is closed.
@MainActor
@Observable
final class DevToolsMonitor {
    struct StatusBanner: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case success
            case warning
        }
        let kind: Kind
        let text: String
    }

    private(set) var ports: [LocalPortEntry] = []
    private(set) var sshHosts: [SSHHostEntry] = []
    private(set) var isRefreshing = false
    private(set) var hasLoaded = false
    private(set) var selectedTab: DevToolsTab = .ports
    private(set) var statusBanner: StatusBanner?
    private(set) var copiedID: String?
    private(set) var stoppingPIDs: Set<Int32> = []
    private(set) var isWatching = false

    @ObservationIgnored private var userSelectedTab = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var stopFollowUpTask: Task<Void, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var bannerTask: Task<Void, Never>?

    @ObservationIgnored private let load: @Sendable () async -> DevToolsSnapshot
    @ObservationIgnored private let openURL: @MainActor (URL) -> Bool
    @ObservationIgnored private let copyText: @MainActor (String) -> Void
    @ObservationIgnored private let signalProcess: @Sendable (Int32, Int32) -> Int32
    @ObservationIgnored private let openSSHHost: @MainActor (SSHHostEntry) async -> Bool
    @ObservationIgnored private let ownPID: Int32
    @ObservationIgnored private let refreshAfterStopDelay: Duration
    @ObservationIgnored private let bannerDuration: Duration

    init(
        load: @escaping @Sendable () async -> DevToolsSnapshot,
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        copyText: @escaping @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        },
        signalProcess: @escaping @Sendable (Int32, Int32) -> Int32 = { pid, sig in Darwin.kill(pid, sig) },
        openSSHHost: @escaping @MainActor (SSHHostEntry) async -> Bool = { await TerminalLauncher.openSSH($0) },
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        refreshAfterStopDelay: Duration = .milliseconds(350),
        bannerDuration: Duration = .milliseconds(1800)
    ) {
        self.load = load
        self.openURL = openURL
        self.copyText = copyText
        self.signalProcess = signalProcess
        self.openSSHHost = openSSHHost
        self.ownPID = ownPID
        self.refreshAfterStopDelay = refreshAfterStopDelay
        self.bannerDuration = bannerDuration
    }

    convenience init() {
        let probe = DevToolsProbe()
        self.init(load: { await probe.snapshot() })
    }

    func setWatching(_ on: Bool) {
        guard on != isWatching else { return }
        isWatching = on
        if !on {
            refreshTask?.cancel()
            refreshTask = nil
            stopFollowUpTask?.cancel()
            stopFollowUpTask = nil
            connectTask?.cancel()
            connectTask = nil
            bannerTask?.cancel()
            bannerTask = nil
            // Clear cached port rows on close so reopening never displays stale PIDs before the fresh scan completes.
            ports = []
            hasLoaded = false
            isRefreshing = false
            stoppingPIDs = []
            statusBanner = nil
            copiedID = nil
            return
        }
        refreshNow()
    }

    func selectTab(_ tab: DevToolsTab) {
        userSelectedTab = true
        selectedTab = tab
    }

    func refreshNow() {
        refresh(afterStopping: nil)
    }

    private func refresh(afterStopping stoppedEntry: LocalPortEntry?) {
        refreshTask?.cancel()
        isRefreshing = true
        refreshTask = Task { [weak self, load] in
            let snapshot = await load()
            guard !Task.isCancelled, let self else { return }
            let wasFirstLoad = !self.hasLoaded
            self.ports = snapshot.ports
            self.sshHosts = snapshot.sshHosts
            self.hasLoaded = true
            self.isRefreshing = false
            // Always clear stopping state after a scan so a server that ignored SIGTERM can be retried.
            self.stoppingPIDs.removeAll()
            if let stoppedEntry {
                let stillListening = snapshot.ports.contains { $0.pid == stoppedEntry.pid && $0.port == stoppedEntry.port }
                if stillListening {
                    self.showBanner(.warning, "Still running :\(stoppedEntry.port)")
                } else {
                    self.showBanner(.success, "Stopped :\(stoppedEntry.port)")
                }
            }
            if wasFirstLoad, !self.userSelectedTab, snapshot.ports.isEmpty, !snapshot.sshHosts.isEmpty {
                self.selectedTab = .ssh
            }
        }
    }

    func openInBrowser(_ entry: LocalPortEntry) {
        guard let url = entry.url else { return }
        if openURL(url) {
            showBanner(.success, "Opened :\(entry.port)")
        } else {
            showBanner(.warning, "Could not open :\(entry.port)")
        }
    }

    func copyURL(_ entry: LocalPortEntry) {
        copyText(entry.urlString)
        copiedID = entry.id
        showBanner(.success, "Copied \(entry.bindLabel):\(entry.port)")
    }

    func copySSHCommand(_ host: SSHHostEntry) {
        let command = TerminalApp.sshCLICommand(for: host.alias)
        copyText(command)
        copiedID = host.id
        showBanner(.success, "Copied \(command)")
    }

    func stopProcess(_ entry: LocalPortEntry) {
        guard !isRefreshing, ports.contains(where: { $0.id == entry.id }) else { return }
        guard entry.pid > 1, entry.pid != ownPID else {
            showBanner(.warning, "Cannot stop this process")
            return
        }
        stoppingPIDs.insert(entry.pid)
        let status = signalProcess(entry.pid, SIGTERM)
        if status == 0 {
            showBanner(.warning, "Stopping :\(entry.port)…")
            stopFollowUpTask?.cancel()
            stopFollowUpTask = Task { [weak self, refreshAfterStopDelay] in
                try? await Task.sleep(for: refreshAfterStopDelay)
                guard !Task.isCancelled, let self, self.isWatching else { return }
                self.refresh(afterStopping: entry)
            }
        } else {
            stoppingPIDs.remove(entry.pid)
            showBanner(.warning, "Could not stop :\(entry.port)")
        }
    }

    func connectSSH(_ host: SSHHostEntry) {
        connectTask?.cancel()
        connectTask = Task { [weak self, openSSHHost] in
            let opened = await openSSHHost(host)
            guard !Task.isCancelled, let self, self.isWatching else { return }
            if opened {
                self.showBanner(.success, "Opened \(host.alias)")
            } else {
                self.showBanner(.warning, "Could not open \(host.alias)")
            }
        }
    }

    private func showBanner(_ kind: StatusBanner.Kind, _ text: String) {
        statusBanner = StatusBanner(kind: kind, text: text)
        bannerTask?.cancel()
        bannerTask = Task { [weak self, bannerDuration] in
            try? await Task.sleep(for: bannerDuration)
            guard !Task.isCancelled, let self else { return }
            self.statusBanner = nil
            self.copiedID = nil
        }
    }
}

/// Keeps the Dev Tools page among the island's pages while opted in. Never shows in the closed island.
@MainActor
final class DevToolsSource: ActivitySource {
    private var host: ActivityHost?

    func start(_ host: ActivityHost) {
        self.host = host
        host.upsert(Activity(id: IslandModel.devToolsID, source: "devtools", priority: .background, content: .devTools, startedAt: .distantPast))
    }

    func stop() {
        host?.end(IslandModel.devToolsID)
        host = nil
    }
}
