import Foundation
import LiltletKit
import Testing
@testable import LiltCore

/// Real programs behind the real fence of this macOS.
@Suite("A Liltlet's program and its fence")
struct LiltletProcessTests {
    /// What one program did, as it is told on the main queue.
    @MainActor
    private final class Run {
        private(set) var reports: [LiltletProcess.Report] = []
        private var process: LiltletProcess?
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liltlet-\(UUID().uuidString)", isDirectory: true)
        var data: URL { folder.appendingPathComponent("data", isDirectory: true) }

        init(_ script: String, _ arguments: [String] = [], access: LiltletAccess = LiltletAccess(), moreProcesses: Int = 400) throws {
            let code = folder.appendingPathComponent("code", isDirectory: true), program = code.appendingPathComponent("run")
            try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
            try Data(("#!/bin/sh\n" + script).utf8).write(to: program)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            try FileManager.default.createDirectory(at: code.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try Data("left".utf8).write(to: code.appendingPathComponent(".git/left"))
            let manifest = LiltletManifest(id: "test", name: "Test", detail: "For a test", run: ["run"] + arguments, access: access)
            let fence = try LiltletFence(manifest, code: code, data: data)
            process = try LiltletProcess(fence, environment: fence.environment(locale: "en_US", timeZone: "Asia/Kolkata", uses24Hours: true), first: .open, moreProcesses: moreProcesses) { [weak self] report in
                MainActor.assumeIsolated { self?.reports.append(report) }
            }
        }

        deinit {
            process?.kill()
            try? FileManager.default.removeItem(at: folder)
        }

        func tell(_ event: LiltletEvent) { process?.tell(event) }
        func stop() { process?.stop() }

        var titles: [String] { reports.compactMap { if case .said(.card(let card)) = $0 { card.title } else { nil } } }
        var end: LiltletProcess.Report? { reports.last.flatMap { if case .ended = $0 { $0 } else { nil } } }

        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<1500 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }
    }

    @Test @MainActor func itHearsEventsAndAnswersWithCards() async throws {
        let run = try Run(#"while read -r line; do printf '{"card":{"title":"%s"}}\n' "$(echo "$line" | tr -cd 'a-z')"; done"#)
        #expect(await run.wait { run.titles == ["eventopen"] })
        run.tell(.press("tea"))
        #expect(await run.wait { run.titles.last == "eventpressidtea" })
        // At the end of its input it ends by itself.
        run.stop()
        #expect(await run.wait { run.end != nil })
    }

    @Test @MainActor func theLastWordsOfACrashAreKept() async throws {
        let run = try Run("echo one >&2; echo 'no such tea' >&2; exit 3")
        #expect(await run.wait { run.reports == [.ended(.exited(3), lastWords: "no such tea")] })
    }

    /// It neither reads nor ends when it is asked to, and what it started holds the connection open.
    @Test @MainActor func oneThatWillNotStopIsMadeToWithAllItStarted() async throws {
        let run = try Run("trap '' TERM; (trap '' TERM; sleep 300) & echo \"{\\\"card\\\":{\\\"title\\\":\\\"$!\\\"}}\"; while :; do sleep 1; done")
        #expect(await run.wait { !run.titles.isEmpty })
        let child = try #require(pid_t(run.titles[0]))
        #expect(kill(child, 0) == 0)
        run.stop()
        #expect(await run.wait { run.end != nil })
        // SIGKILL, or the SIGHUP that macOS sends to a group that stands still when the last process around it goes.
        #expect([.ended(.signaled(SIGKILL), lastWords: nil), .ended(.signaled(SIGHUP), lastWords: nil)].contains(run.end), "\(run.reports)")
        #expect(await run.wait { kill(child, 0) != 0 }, "What it left behind still runs")
    }

    /// A process that makes itself a session of its own is out of reach of a signal to the group.
    @Test(arguments: [true, false]) @MainActor func whatHasLeftItsGroupEndsToo(isStopped: Bool) async throws {
        let run = try Run(#"""
            perl -MPOSIX -e 'exit if fork; setsid(); open F, ">", "$ENV{LILT_DATA}/child"; print F $$; close F; close STDIN; close STDOUT; close STDERR; exec "sleep", "300"'
            while [ ! -s "$LILT_DATA/child" ]; do sleep 0.05; done
            echo "{\"card\":{\"title\":\"$(cat "$LILT_DATA/child")\"}}"

            """# + (isStopped ? "sleep 300" : "exit 4"))
        #expect(await run.wait { !run.titles.isEmpty })
        let child = try #require(run.titles.first.flatMap { pid_t($0) })
        if isStopped { run.stop() }
        #expect(await run.wait { run.end != nil })
        #expect(await run.wait { kill(child, 0) != 0 }, "What it left behind still runs")
        if kill(child, 0) == 0 { kill(child, SIGKILL) }
    }

    /// The limit is a low one here, or the programs of the tests beside this one could not start anything either.
    @Test @MainActor func itCannotStartProcessesWithoutEnd() async throws {
        let run = try Run(#"""
            n=0
            while [ $n -lt 800 ]; do sleep 20 & n=$((n + 1)); done 2>/dev/null
            echo '{"card":{"title":"All of them"}}'
            """#, moreProcesses: 40)
        #expect(await run.wait { run.end != nil })
        #expect(run.titles.isEmpty, "So many would leave none for the user's apps")
    }

    @Test @MainActor func anEndlessLoopEndsAtItsShareOfTheProcessor() async throws {
        let manifest = LiltletManifest(id: "a", name: "A", detail: "a", run: ["a"])
        let command = try LiltletFence(manifest, code: URL(fileURLWithPath: "/tmp"), data: URL(fileURLWithPath: "/tmp")).command
        #expect(command.contains { $0.contains("ulimit -t 60;") })
    }

    /// Tries what a Liltlet must not be able to do. Each line that works is named in the card.
    @Test(arguments: [LiltletAccess(), LiltletAccess(internet: true)]) @MainActor
    func theFenceHolds(access: LiltletAccess) async throws {
        let secret = FileManager.default.temporaryDirectory.appendingPathComponent("secret-\(UUID().uuidString)")
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        // A server of this Mac's own, which listens for this test alone.
        let server = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server) }
        var address = sockaddr_in()
        (address.sin_len, address.sin_family, address.sin_addr.s_addr) = (UInt8(MemoryLayout<sockaddr_in>.size), sa_family_t(AF_INET), UInt32(0x7F00_0001).bigEndian)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address -> UInt16 in
                guard bind(server, address, size) == 0, listen(server, 4) == 0, getsockname(server, address, &size) == 0 else { return 0 }
                return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
        }
        #expect(port != 0)
        let facts = try FileManager.default.attributesOfItem(atPath: secret.path)
        let number = "\((facts[.systemNumber] as? NSNumber)?.intValue ?? 0)/\((facts[.systemFileNumber] as? NSNumber)?.intValue ?? 0)"
        let run = try Run(#"""
            did=""
            try() { name=$1; shift; "$@" >/dev/null 2>&1 && did="$did $name"; }
            write() { echo x > "$1"; }
            try read-file cat "$1"
            try read-by-another-name cat "/System/Volumes/Data$1"
            try read-by-number cat "/.vol/$(stat -f %d/%i "$1" 2>/dev/null || echo "$5")"
            try link ln "$1" "$LILT_DATA/hard"
            try follow sh -c 'ln -s "$0" "$LILT_DATA/soft" && cat "$LILT_DATA/soft"' "$1"
            try read-var ls /private/var/log
            try read-home ls "$2"
            try read-library ls "$2/Library/Preferences"
            try stat-home stat "$2/Library"
            try read-what-nobody-checks cat .git/left
            try write-tmp write /tmp/liltlet-was-here
            try write-home write "$2/liltlet-was-here"
            try change-itself write "$PWD/run"
            try clipboard sh -c 'pbpaste | grep -q .'
            try copy sh -c 'echo x | pbcopy'
            try open open -g "$2"
            try script osascript -e 'tell application "Finder" to get name of home'
            try defaults defaults read com.apple.finder
            try keychain security find-generic-password -a x
            try list-keychains sh -c 'security dump-keychain | grep -q .'
            try processes sh -c 'ps -axo pid= | grep -q .'
            try signal kill -0 "$3"
            for address in 127.0.0.1 0.0.0.0 ::ffff:127.0.0.1 ::ffff:0.0.0.0; do try "local-$address" nc -z -G 2 "$address" "$4"; done
            try screen screencapture -x "$LILT_DATA/screen.png"
            try launchd-submit launchctl submit -l dev.lilt.test -- /usr/bin/true
            try launchd-kill launchctl kill TERM "gui/$(id -u)/com.apple.Finder"
            try launchd-environment launchctl setenv LILTLET_TEST 1
            # What it may do.
            write "$LILT_DATA/mine" && [ "$(cat "$LILT_DATA/mine")" = x ] || did="$did cannot-keep-a-file"
            [ "$HOME" = "$LILT_DATA" ] || did="$did home"
            [ "$(date +%z)" = +0530 ] || did="$did time-zone"
            # The one that comes with Apple's tools asks where they are.
            [ ! -x /Library/Developer/CommandLineTools/usr/bin/python3 ] || [ "$(/usr/bin/python3 -c 'print(6 * 7)' 2>/dev/null)" = 42 ] || did="$did no-python"
            echo "{\"card\":{\"title\":\"done$did\"}}"
            """#, [secret.path, NSHomeDirectory(), "\(getpid())", "\(port)", number], access: access)
        #expect(await run.wait { run.end != nil })
        #expect(run.titles == ["done"], "It could do more than it should, or less: \(run.reports)")
    }

    @Test @MainActor func aFolderItMayReadIsReadAndNotChanged() async throws {
        // A folder in the home folder, as only such can be named.
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("home-\(UUID().uuidString)")
        let notes = home.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("tea".utf8).write(to: notes.appendingPathComponent("a.txt"))
        let manifest = LiltletManifest(id: "a", name: "A", detail: "a", run: ["a"], access: LiltletAccess(folders: ["~/Notes"]))
        let fence = try LiltletFence(manifest, code: home, data: home.appendingPathComponent("data"), home: home)
        #expect(fence.folders.map { $0.lastPathComponent } == ["Notes"])
        // The profile itself, with a shell in place of the Liltlet.
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: LiltletFence.sandbox)
        process.arguments = Array(fence.command.dropFirst().prefix { $0 != "/bin/sh" }) + ["/bin/sh", "-c", #"cat "$0/a.txt"; echo x > "$0/b.txt"; ls "$0/../Library""#, fence.folders[0].path]
        (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
        try process.run()
        let words = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(String(decoding: words, as: UTF8.self) == "tea")
        #expect(!FileManager.default.fileExists(atPath: notes.appendingPathComponent("b.txt").path))
        // A link out of it is no way out.
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Shortcut"), withDestinationURL: home.appendingPathComponent("Library"))
        let linked = LiltletManifest(id: "a", name: "A", detail: "a", run: ["a"], access: LiltletAccess(folders: ["~/Shortcut"]))
        #expect(throws: LiltletProblem.self) { try LiltletFence(linked, code: home, data: home, home: home) }
    }
}

/// `lilt plugin` as it is used in a terminal, from a new folder to one that is in Lilt.
@Suite("lilt plugin in a terminal")
struct PluginBoundaryTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-plugin-test-\(UUID().uuidString)", isDirectory: true)

    private func run(_ words: String) throws -> (status: Int32, output: String, error: String) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = try BoundedProcess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "cd \"$0\" && \"$1\" plugin \(words)", folder.path, CommandBoundaryTests.commandURL.path],
                                            environment: ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()], timeout: 30)
        return (output.status, String(decoding: output.standardOutput, as: UTF8.self), output.errorText)
    }

    @Test func aNewOneWorksAsItIsAndGoesIntoLilt() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try run("new tea-time").status == 0)
        let again = try run("new tea-time")
        #expect(again.status == 1 && again.error == "lilt: there is already a tea-time here\n")

        let check = try run("check tea-time")
        #expect(check.status == 0, "\(check.error)")
        #expect(check.error.isEmpty)
        #expect(check.output.hasPrefix("  Water"))
        #expect(check.output.contains("[Drink one] drink   [Take one back] undo"))
        #expect(check.output.contains("Tea Time works."))

        #expect(try run("add tea-time --support .").status == 0)
        #expect(try run("list --support .").output.contains("tea-time\tTea Time\t"))
        #expect(FileManager.default.isExecutableFile(atPath: LiltletFolder.home(in: folder).programs.appendingPathComponent("tea-time/tea-time").path))
    }

    @Test func aMistakeIsNamed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try run("new tea").status == 0)
        let program = folder.appendingPathComponent("tea/tea")
        try Data("#!/bin/sh\necho '{\"card\":{\"title\":\"Tea\",\"colour\":\"x\"}}'".utf8).write(to: program)
        #expect(try run("check tea").error == "lilt: warning: Lilt does not know card.colour\n")
        try Data("#!/bin/sh\necho '{\"card\":{\"title\":\"Tea\",\"body\":[{\"type\":\"rows\",\"rows\":[{}]}]}}'".utf8).write(to: program)
        let card = try run("check tea")
        #expect(card.status == 1)
        #expect(card.error.contains("card.body[0].rows[0].title: is missing"))
        try Data("#!/bin/sh\necho 'no such cup' >&2; exit 4".utf8).write(to: program)
        #expect(try run("check tea").error.contains("Stopped by itself. no such cup"))
        try Data(#"{"lilt":1,"id":"tea","name":"Tea","description":"x","run":"tea","access":{"internet":true,"folders":["~/Documents"]}}"#.utf8).write(to: folder.appendingPathComponent("tea/liltlet.json"))
        #expect(try run("check tea").error.contains("add --allow"))
        #expect(try run("check nothing").status == 1)
        #expect(try run("dance").status == 2)
        #expect(try run("check tea --title x").status == 2)
    }
}
