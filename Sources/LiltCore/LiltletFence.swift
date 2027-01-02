import Foundation
import LiltletKit

/// How a Liltlet's program is started, and what macOS keeps it from.
///
/// The fence is macOS's own sandbox. Everything is refused that is not named here, so a Liltlet, and every program it
/// starts, can read macOS and installed tools but not the data of those tools, its own folder, the folders that the user
/// agreed to, and write only in the one folder it is given. It cannot reach other apps, the clipboard, the keychain, the screen or a service on this Mac.
public struct LiltletFence: Equatable, Sendable {
    /// Its folder, which it can read and not change.
    public var code: URL
    /// Where it may keep files. It is its home folder, as far as it knows.
    public var data: URL
    public var home: URL
    public var manifest: LiltletManifest
    /// The folders of `manifest.access`, with their links followed.
    public var folders: [URL]
    /// The user's processes, all together, at which it can start no more.
    var mostProcesses: Int?
    /// The name of a service that does not exist and that only a program behind this fence may ask for. That tells its programs from all others.
    var mark: String?

    /// Nil words why it cannot be fenced in as its manifest says.
    public init(_ manifest: LiltletManifest, code: URL, data: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws(LiltletProblem) {
        (self.manifest, self.home, self.code, self.data) = (manifest, Self.real(home), Self.real(code), Self.real(data))
        let inHome = self.home.path + "/"
        folders = []
        for (index, folder) in manifest.access.folders.enumerated() {
            let place = Self.real(self.home.appendingPathComponent(String(folder.dropFirst(2))))
            // A link can lead to what the manifest may not name.
            let steps = place.path.hasPrefix(inHome) ? place.path.dropFirst(inHome.count).split(separator: "/") : []
            guard let first = steps.first, first.lowercased() != "library", !steps.contains(where: { $0.hasPrefix(".") }) else {
                throw LiltletProblem("access.folders[\(index)]", "\(folder) leads to a place that Liltlets may not read")
            }
            folders.append(place)
        }
    }

    /// The sandbox knows a place only by its real path, without links. What is not there yet is in a place that may be reached by one.
    private static func real(_ url: URL) -> URL {
        if let path = realpath(url.path, nil) {
            defer { free(path) }
            return URL(fileURLWithPath: String(cString: path))
        }
        let place = url.deletingLastPathComponent()
        return place.path == url.path ? url : real(place).appendingPathComponent(url.lastPathComponent)
    }

    public static let sandbox = "/usr/bin/sandbox-exec"

    /// A minute of work for the processor is a lot for a card. One that stays may run for days.
    var processorSeconds: Int { manifest.access.stays ? 600 : 60 }
    /// The largest file it may write, in blocks of 512 bytes: 50 MB.
    static let fileBlocks = 102_400

    /// The program to start, with what it is given. `sh` sets the limits that the kernel keeps and then becomes the program.
    public var command: [String] {
        var command = [Self.sandbox, "-p", profile]
        for (name, url) in places { command += ["-D", "\(name)=\(url.path)"] }
        let processes = mostProcesses.map { "ulimit -u \($0) 2>/dev/null; " } ?? ""
        return command + ["/bin/sh", "-c", "ulimit -c 0; ulimit -f \(Self.fileBlocks); ulimit -t \(processorSeconds); \(processes)exec \"$@\"", manifest.id,
                          code.appendingPathComponent(manifest.run[0]).path] + manifest.run.dropFirst()
    }

    /// Nothing of Lilt's own environment, which can hold keys.
    public func environment(locale: String, timeZone: String, uses24Hours: Bool) -> [String: String] {
        ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": data.path, "TMPDIR": data.appendingPathComponent("tmp").path + "/",
         "LANG": "en_US.UTF-8", "TZ": timeZone, "LILT": "\(LiltletManifest.version)", "LILT_DATA": data.path, "LILT_LOCALE": locale, "LILT_HOURS": uses24Hours ? "24" : "12",
         "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1"]
    }

    private var places: [(String, URL)] {
        [("HOME", home), ("CODE", code), ("DATA", data)] + folders.enumerated().map { ("FOLDER\($0.offset)", $0.element) }
    }

    /// Paths go in as parameters and never as part of the text, so no folder's name can change a rule. The last rule that fits counts.
    /// What `LiltletFolder` passes over in the Liltlet's folder can change without anybody being asked, so it cannot be read there.
    /// TrustEvaluationAgent is whom Apple's own curl and Python ask whether a server's certificate is good.
    /// The sandbox does not take ::ffff:127.0.0.1 for this Mac, so there is no IPv6. Nearly everything has an IPv4 address too,
    /// and on a network with IPv6 alone macOS can translate.
    public var profile: String {
        let others = ["DATA"] + folders.indices.map { "FOLDER\($0)" }
        var rules = """
            (version 1)
            (deny default)
            (allow process-exec process-fork)
            (allow signal process-info* (target same-sandbox))
            (allow sysctl-read)
            (allow ipc-posix-sem)
            (allow ipc-posix-shm-read-data (ipc-posix-name "apple.shm.notification_center"))
            (allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo") (global-name "com.apple.system.notification_center"))
            (allow file-read* file-map-executable)
            (deny file-read* file-map-executable
              (subpath "/Users") (subpath "/Volumes") (subpath "/Network") (subpath "/System/Volumes/Data") (subpath "/private/tmp") (subpath "/private/var")
              (subpath "/Library/Keychains") (subpath "/Library/Logs") (subpath "/Library/Application Support") (regex #"^/(opt/homebrew|opt/local|usr/local)/var(/|$)")
              (subpath (param "HOME")))
            (allow file-read* (subpath "/private/var/db/timezone") (subpath "/private/var/select") (literal "/private/var/db/xcode_select_link"))
            (allow file-read-metadata (literal "/private/var") (literal "/private/var/db") \((["CODE"] + others).map { "(path-ancestors (param \"\($0)\"))" }.joined(separator: " ")))
            (allow file-read* file-map-executable (subpath (param "CODE")))
            (deny file-read* file-map-executable (regex #"/\\.(git|DS_Store)(/|$)"))
            (allow file-read* file-map-executable \(others.map { "(subpath (param \"\($0)\"))" }.joined(separator: " ")))
            (allow file-write* (subpath (param "DATA")))
            (allow file-write-data (literal "/dev/null") (literal "/dev/zero") (literal "/dev/dtracehelper") (regex #"^/dev/fd/"))
            (allow file-ioctl (literal "/dev/dtracehelper"))

            """
        if let mark { rules += "(allow mach-lookup (global-name \"\(mark)\"))\n" }
        if manifest.access.internet {
            rules += """
                (allow system-socket)
                (allow network-outbound (remote ip4 "*:*") (literal "/private/var/run/mDNSResponder"))
                (deny network-outbound (remote ip "localhost:*"))
                (allow file-read-metadata (literal "/private/var/run"))
                (allow file-read* (literal "/private/var/run/mDNSResponder") (literal "/private/var/run/resolv.conf"))
                (allow mach-lookup
                  (global-name "com.apple.SystemConfiguration.DNSConfiguration") (global-name "com.apple.SystemConfiguration.configd")
                  (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent") (global-name "com.apple.TrustEvaluationAgent")
                  (global-name "com.apple.networkd") (global-name "com.apple.dnssd.service"))

                """
        }
        return rules
    }
}

extension LiltletAccess {
    /// What the user agrees to, in Lilt's words and not in the Liltlet's.
    public var words: [(symbol: String, text: String)] {
        var words: [(String, String)] = []
        if internet { words.append(("network", "Use the internet and your network. Lilt does not see whom it asks or what it sends.")) }
        if !folders.isEmpty { words.append(("folder", "Read everything in \(folders.formatted(.list(type: .and))). It can change nothing there.")) }
        if internet, !folders.isEmpty { words.append(("exclamationmark.triangle", "With both, it could send what it reads to someone.")) }
        if stays { words.append(("infinity", "Go on working after you close its page, and then show on the closed island.")) }
        return words
    }

    /// What it cannot do, to go on from "It cannot".
    public var limits: [(symbol: String, text: String)] {
        var limits: [(String, String)] = []
        if !internet { limits.append(("network.slash", "Use the internet.")) }
        limits.append(("lock", folders.isEmpty ? "Read your files, your clipboard, your passwords or other apps." : "Read anything else of yours, such as your clipboard, your passwords or other apps."))
        if !stays { limits.append(("moon.zzz", "Run while its page is closed.")) }
        return limits
    }
}
