import Foundation
import Testing
@testable import LiltCore

@Suite("Localhost port parsing")
struct LocalPortParserTests {
    @Test func parsesFieldOutputDeduplicatesDualStackAndSortsDevPortsFirst() {
        let output = """
        p1001
        cnode
        n[::1]:3000
        n127.0.0.1:3000
        p1002
        cCode\\x20Helper
        n127.0.0.1:51234
        p1003
        cpostgres
        n*:5432
        n[::]:5432
        p1004
        cPython
        n127.0.0.1:8000 (LISTEN)
        n127.0.0.1:8000->127.0.0.1:59123
        p9999
        cLilt
        n127.0.0.1:4123
        """

        let entries = LocalPortParser.parseLsof(output, excludingPID: 9999)
        #expect(entries.count == 4)

        #expect(entries[0].pid == 1001)
        #expect(entries[0].port == 3000)
        #expect(entries[0].processName == "node")
        #expect(entries[0].address == "127.0.0.1")
        #expect(entries[0].urlString == "http://localhost:3000")
        #expect(entries[0].serviceKind == .node)

        #expect(entries[1].pid == 1003)
        #expect(entries[1].port == 5432)
        #expect(entries[1].address == "*")
        #expect(entries[1].urlString == "http://localhost:5432")
        #expect(entries[1].serviceKind == .database)

        #expect(entries[2].pid == 1004)
        #expect(entries[2].port == 8000)
        #expect(entries[2].serviceKind == .python)

        // Ephemeral ports sort after development ports.
        #expect(entries[3].pid == 1002)
        #expect(entries[3].port == 51234)
        #expect(entries[3].processName == "Code Helper")
        #expect(entries[3].isEphemeral)
    }

    @Test func preservesExplicitLanBindAddressInURL() {
        let output = """
        p42
        ccaddy
        n192.168.1.25:8080
        """
        let entries = LocalPortParser.parseLsof(output)
        #expect(entries.count == 1)
        #expect(!entries[0].isLocalhostBind)
        #expect(entries[0].urlString == "http://192.168.1.25:8080")
        #expect(entries[0].bindLabel == "192.168.1.25")
        #expect(entries[0].serviceKind == .web)
    }

    @Test func ignoresMalformedPortsAndNonPositivePIDs() {
        let output = """
        p0
        cbad
        n127.0.0.1:3000
        p120
        cnode
        n127.0.0.1:0
        n127.0.0.1:99999
        n[::1]
        n127.0.0.1:5173
        """
        let entries = LocalPortParser.parseLsof(output)
        #expect(entries.map(\.port) == [5173])
    }

    @Test func filtersEntriesByPortProcessOrServiceKind() {
        let vite = LocalPortEntry(pid: 10, port: 5173, processName: "node")
        #expect(vite.matches(""))
        #expect(vite.matches(":5173"))
        #expect(vite.matches("517"))
        #expect(vite.matches("NODE"))
        #expect(!vite.matches("postgres"))
    }
}

@Suite("SSH config parsing")
struct SSHConfigParserTests {
    @Test func parsesConcreteHostsSkipsWildcardsAndAppliesFallbackDefaults() {
        let config = """
        Host prod prod-backup *.prod.internal !prod-bad
            HostName 10.0.1.4 # primary box
            User=deploy
            Port 2222
            ProxyJump bastion

        Host staging
            HostName = staging.example.com
            Port 22

        Host -oProxyCommand=evil
            HostName 127.0.0.1

        Match exec "test -f /tmp/foo"
            User overridden
            Port 9999

        # Fallback defaults at bottom (OpenSSH first-match-wins)
        Host *
            User default-user
            IdentityFile "~/.ssh/id_ed25519"
        """

        let hosts = SSHConfigParser.parse(config)
        #expect(hosts.map(\.alias) == ["prod", "prod-backup", "staging"])

        #expect(hosts[0].hostName == "10.0.1.4")
        #expect(hosts[0].user == "deploy")
        #expect(hosts[0].port == 2222)
        #expect(hosts[0].proxyJump == "bastion")
        #expect(hosts[0].identityFile == "~/.ssh/id_ed25519")
        #expect(hosts[0].subtitle == "deploy@10.0.1.4:2222 · via bastion")

        #expect(hosts[1].hostName == "10.0.1.4")
        #expect(hosts[1].user == "deploy")

        // Inherits User from Host *, keeps Port 22 hidden in subtitle, ignores Match block above.
        #expect(hosts[2].hostName == "staging.example.com")
        #expect(hosts[2].user == "default-user")
        #expect(hosts[2].port == 22)
        #expect(hosts[2].subtitle == "default-user@staging.example.com")
    }

    @Test func followsOpenSSHFirstMatchWinsAcrossTopLevelWildcardsNegationsAndProxyJumpNone() {
        let config = """
        # Directives before first Host apply first to every host.
        IdentityFile ~/.ssh/global_key

        Host *
            User global-first

        Host *.internal !bastion.internal
            Port 2202
            ProxyJump jumpbox

        Host api.internal
            User deploy
            Port 2222

        Host direct.internal
            ProxyJump none

        Host bastion.internal
            HostName 198.51.100.10
        """
        let hosts = SSHConfigParser.parse(config)
        #expect(hosts.map(\.alias) == ["api.internal", "direct.internal", "bastion.internal"])

        // Earlier Host * wins User over later Host api.internal, and earlier *.internal wins Port and ProxyJump.
        #expect(hosts[0].user == "global-first")
        #expect(hosts[0].port == 2202)
        #expect(hosts[0].proxyJump == "jumpbox")
        #expect(hosts[0].identityFile == "~/.ssh/global_key")

        // Negated pattern !bastion.internal prevents *.internal from matching bastion.internal.
        #expect(hosts[2].user == "global-first")
        #expect(hosts[2].port == nil)
        #expect(hosts[2].proxyJump == nil)

        // ProxyJump none placed BEFORE a wildcard blocks the later ProxyJump.
        let noneConfig = """
        Host localbox
            HostName 127.0.0.1
            ProxyJump none

        Host *
            ProxyJump bastion
        """
        let noneHosts = SSHConfigParser.parse(noneConfig)
        #expect(noneHosts.count == 1)
        #expect(noneHosts[0].proxyJump == nil)
    }

    @Test func firstWinsWhenHostAppearsTwice() {
        let config = """
        Host api
            HostName first.internal
            User alice

        Host api
            HostName second.internal
            User bob
            Port 2200
        """
        let hosts = SSHConfigParser.parse(config)
        #expect(hosts.count == 1)
        #expect(hosts[0].hostName == "first.internal")
        #expect(hosts[0].user == "alice")
        #expect(hosts[0].port == 2200)
    }

    @Test func resolvesIncludesAndStopsCycles() {
        let root = """
        Include conf.d/*
        Host main
            HostName main.local
        """
        let childA = """
        Include loop.conf
        Host worker-a
            HostName 10.0.0.10
        """
        let loop = """
        Include conf.d/*
        Host worker-b
            HostName 10.0.0.11
        """

        let hosts = SSHConfigParser.parse(root) { pattern in
            switch pattern {
            case "conf.d/*": [("a.conf", childA)]
            case "loop.conf": [("loop.conf", loop)]
            default: []
            }
        }
        #expect(hosts.map(\.alias) == ["worker-b", "worker-a", "main"])
    }
}

@Suite("Terminal selection and SSH command script")
struct TerminalAppTests {
    @Test func prefersRunningTerminalThenInstalledThenTerminalApp() {
        let installed: Set<String> = [TerminalApp.ghostty.bundleID, TerminalApp.iterm.bundleID, TerminalApp.terminal.bundleID]
        #expect(TerminalApp.pick(open: [TerminalApp.iterm.bundleID], installed: installed) == .iterm)
        #expect(TerminalApp.pick(open: [], installed: installed) == .ghostty)
        #expect(TerminalApp.pick(preferred: TerminalApp.terminal.bundleID, open: [TerminalApp.ghostty.bundleID], installed: installed) == .terminal)
        #expect(TerminalApp.pick(open: [], installed: []) == .terminal)
    }

    @Test func quotesAliasesSafelyAndRejectsUnsafeTokens() {
        let script = TerminalApp.sshCommandScript(for: "prod-api")
        #expect(script == "#!/bin/sh\nrm -f -- \"$0\"\nexec /usr/bin/ssh -- 'prod-api'\n")
        #expect(TerminalApp.shellQuote("a'b") == "'a'\\''b'")
        #expect(TerminalApp.sshCLICommand(for: "prod-api") == "ssh prod-api")
        #expect(TerminalApp.sshCLICommand(for: "#hashbox") == "ssh -- '#hashbox'")
        #expect(TerminalApp.sshCLICommand(for: "a'b") == "ssh -- 'a'\\''b'")
        #expect(TerminalApp.sshCommandScript(for: "-oProxyCommand=id") == nil)
        #expect(TerminalApp.sshCommandScript(for: "host with space") == nil)
        #expect(TerminalApp.sshCommandScript(for: "host\ninjected") == nil)
        #expect(TerminalApp.sshCommandScript(for: "*.prod") == nil)
    }
}

@Suite("The Dev Tools page in the island")
struct DevToolsPageTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let devTools = Activity(id: IslandModel.devToolsID, source: "devtools", priority: .background, content: .devTools, startedAt: .distantPast)

    @Test func neverShowsWhenClosedPairsInDuoOrFloats() {
        #expect(!devTools.showsWhenClosed)
        #expect(!devTools.canFloat)
        #expect(!LiltPart.devTools.isOnAtFirst)

        var model = IslandModel()
        _ = model.reduce(.upsert(devTools, alert: false), now: now)
        #expect(model.presentation == .dormant)
        #expect(model.pages == [.activity(IslandModel.devToolsID), .home])
        #expect(!model.showsPage(of: IslandModel.devToolsID))

        _ = model.reduce(.command(.expand), now: now)
        #expect(!model.showsPage(of: IslandModel.devToolsID))
        _ = model.reduce(.selectPage(.activity(IslandModel.devToolsID)), now: now)
        #expect(model.showsPage(of: IslandModel.devToolsID))
        _ = model.reduce(.selectPage(.home), now: now)
        #expect(!model.showsPage(of: IslandModel.devToolsID))
    }
}
