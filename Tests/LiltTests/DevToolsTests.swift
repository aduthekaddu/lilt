import AppKit
import Darwin
import Foundation
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

@MainActor
@Suite("Dev Tools monitor")
struct DevToolsMonitorTests {
    private actor Counter {
        var count = 0
        var snapshot = DevToolsSnapshot.empty
        func set(_ next: DevToolsSnapshot) { snapshot = next }
        func load() -> DevToolsSnapshot {
            count += 1
            return snapshot
        }
    }

    @Test func doesZeroWorkWhenClosedAndLoadsOnceOnOpenWithoutPolling() async throws {
        let counter = Counter()
        await counter.set(DevToolsSnapshot(
            ports: [LocalPortEntry(pid: 4201, port: 3000, processName: "node")],
            sshHosts: [SSHHostEntry(alias: "prod", hostName: "10.0.0.5", user: "deploy")]
        ))
        let monitor = DevToolsMonitor(load: { await counter.load() })

        try await Task.sleep(for: .milliseconds(30))
        #expect(await counter.count == 0)
        #expect(!monitor.isWatching)

        monitor.setWatching(true)
        #expect(await until { monitor.hasLoaded && !monitor.isRefreshing })
        #expect(await counter.count == 1)
        #expect(monitor.ports.map(\.port) == [3000])
        #expect(monitor.sshHosts.map(\.alias) == ["prod"])

        // No periodic background polling while open.
        try await Task.sleep(for: .milliseconds(60))
        #expect(await counter.count == 1)

        monitor.setWatching(false)
        #expect(!monitor.isWatching)
        #expect(!monitor.isRefreshing)
    }

    @Test func autoSelectsSSHTabOnFirstLoadWhenOnlySSHHostsExist() async {
        let snapshot = DevToolsSnapshot(
            ports: [],
            sshHosts: [SSHHostEntry(alias: "staging", hostName: "staging.example.com", user: "ubuntu")]
        )
        let monitor = DevToolsMonitor(load: { snapshot })
        monitor.setWatching(true)
        #expect(await until { monitor.hasLoaded })
        #expect(monitor.selectedTab == .ssh)

        // Manual tab selection is preserved on later refreshes.
        monitor.selectTab(.ports)
        monitor.refreshNow()
        #expect(await until { !monitor.isRefreshing })
        #expect(monitor.selectedTab == .ports)
        monitor.setWatching(false)
    }

    @Test func openCopyConnectAndStopRespectSafetyGuards() async {
        final class SignalBox: @unchecked Sendable {
            let lock = NSLock()
            var calls: [(Int32, Int32)] = []
            func record(_ pid: Int32, _ sig: Int32) -> Int32 {
                lock.lock()
                calls.append((pid, sig))
                lock.unlock()
                return 0
            }
            var recorded: [(Int32, Int32)] {
                lock.lock()
                defer { lock.unlock() }
                return calls
            }
        }

        let signals = SignalBox()
        let counter = Counter()
        let port = LocalPortEntry(pid: 5555, port: 5173, processName: "node")
        let host = SSHHostEntry(alias: "prod", hostName: "10.0.1.4", user: "deploy")
        await counter.set(DevToolsSnapshot(ports: [port], sshHosts: [host]))

        var openedURLs: [URL] = []
        var copiedTexts: [String] = []
        var connectedHosts: [String] = []

        let monitor = DevToolsMonitor(
            load: { await counter.load() },
            openURL: { url in openedURLs.append(url); return true },
            copyText: { copiedTexts.append($0) },
            signalProcess: { pid, sig in signals.record(pid, sig) },
            openSSHHost: { h in connectedHosts.append(h.alias); return true },
            ownPID: 7777,
            refreshAfterStopDelay: .milliseconds(10),
            bannerDuration: .seconds(5)
        )

        monitor.setWatching(true)
        #expect(await until { monitor.hasLoaded })

        monitor.openInBrowser(port)
        #expect(openedURLs.map(\.absoluteString) == ["http://localhost:5173"])

        monitor.copyURL(port)
        #expect(copiedTexts == ["http://localhost:5173"])
        #expect(monitor.copiedID == port.id)

        monitor.connectSSH(host)
        #expect(await until { connectedHosts == ["prod"] && monitor.statusBanner?.text == "Opened prod" })

        monitor.copySSHCommand(SSHHostEntry(alias: "#weird"))
        #expect(copiedTexts.last == "ssh -- '#weird'")

        // Never signals own PID, PID <= 1, or unlisted stale entries.
        monitor.stopProcess(LocalPortEntry(pid: 7777, port: 8000, processName: "Lilt"))
        monitor.stopProcess(LocalPortEntry(pid: 1, port: 80, processName: "launchd"))
        #expect(signals.recorded.isEmpty)

        // If the server ignores SIGTERM and stays listening, Stop clears stoppingPIDs so it can be retried.
        monitor.stopProcess(port)
        #expect(signals.recorded.count == 1)
        #expect(signals.recorded[0].0 == 5555 && signals.recorded[0].1 == SIGTERM)
        #expect(await until { monitor.stoppingPIDs.isEmpty && monitor.statusBanner?.text == "Still running :5173" })

        // Once the server actually exits on SIGTERM, the row clears and banner reports Stopped.
        await counter.set(DevToolsSnapshot(ports: [], sshHosts: [host]))
        monitor.stopProcess(port)
        #expect(await until { monitor.ports.isEmpty && monitor.statusBanner?.text == "Stopped :5173" })

        // Closing clears cached ports so reopening cannot signal stale PIDs.
        monitor.setWatching(false)
        #expect(monitor.ports.isEmpty)
        #expect(!monitor.hasLoaded)
    }

    @Test func failedAsyncSSHLaunchShowsWarningInsteadOfOpened() async {
        let host = SSHHostEntry(alias: "prod", hostName: "10.0.1.4")
        let monitor = DevToolsMonitor(
            load: { DevToolsSnapshot(ports: [], sshHosts: [host]) },
            openSSHHost: { _ in false }
        )
        monitor.setWatching(true)
        #expect(await until { monitor.hasLoaded })
        monitor.connectSSH(host)
        #expect(await until { monitor.statusBanner == DevToolsMonitor.StatusBanner(kind: .warning, text: "Could not open prod") })
        monitor.setWatching(false)
    }
}

@Suite("Dev Tools SSH probe")
struct DevToolsProbeTests {
    @Test func readsConfigAndGlobIncludesWithCycleProtection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lilt-devtools-\(UUID().uuidString)", isDirectory: true)
        let confD = root.appendingPathComponent("conf.d", isDirectory: true)
        try FileManager.default.createDirectory(at: confD, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try """
        Include conf.d/*.conf
        Host bastion
            HostName bastion.example.com
            User ops
        """.write(to: root.appendingPathComponent("config"), atomically: true, encoding: .utf8)

        try """
        Include ../config
        Host app-prod
            HostName 10.2.0.10
            User deploy
            Port 2222
        """.write(to: confD.appendingPathComponent("01-prod.conf"), atomically: true, encoding: .utf8)

        let hosts = await DevToolsProbe().readSSHHosts(sshDirectory: root)
        #expect(hosts.map(\.alias) == ["app-prod", "bastion"])
        #expect(hosts[0].subtitle == "deploy@10.2.0.10:2222")
        #expect(hosts[1].subtitle == "ops@bastion.example.com")
    }
}

extension PointerTests {
    @MainActor
    @Suite("Dev Tools drawer view")
    struct DevToolsDrawerViewTests {
        @Test(arguments: OpenSize.allCases)
        func rendersPortsAndSSHTabsWithAccessibleControlsAtEverySize(_ size: OpenSize) async throws {
            let monitor = DevToolsMonitor(load: {
                DevToolsSnapshot(
                    ports: [
                        LocalPortEntry(pid: 2001, port: 3000, processName: "node"),
                        LocalPortEntry(pid: 2002, port: 5432, processName: "postgres"),
                    ],
                    sshHosts: [
                        SSHHostEntry(alias: "prod", hostName: "10.0.1.4", user: "deploy", port: 2222),
                    ]
                )
            })
            monitor.setWatching(true)
            #expect(await until { monitor.hasLoaded })

            let island = PointedIsland()
            defer {
                monitor.setWatching(false)
                island.close()
            }
            island.controller.state.devTools = monitor
            island.controller.updateOpenSize(size)
            island.controller.send(.upsert(
                Activity(id: IslandModel.devToolsID, source: "devtools", priority: .background, content: .devTools, startedAt: .distantPast),
                alert: false
            ))
            await island.open()
            island.controller.send(.selectPage(.activity(IslandModel.devToolsID)))
            await island.pointer.settle(0.4)

            let portWords = await island.pointer.spoken().map(\.words)
            #expect(portWords.contains("Ports, 2"))
            #expect(portWords.contains("SSH, 1"))
            #expect(portWords.contains("Open port 3000 in browser"))
            #expect(portWords.contains("Copy URL for port 3000"))
            #expect(portWords.contains("Stop node on port 3000"))
            #expect(portWords.contains("Refresh dev tools"))

            // Switch to SSH tab and verify Connect control appears.
            monitor.selectTab(.ssh)
            await island.pointer.settle(0.3)
            let sshWords = await island.pointer.spoken().map(\.words)
            #expect(sshWords.contains("Connect to prod in terminal"))
            #expect(sshWords.contains("Copy ssh prod"))
        }
    }
}
