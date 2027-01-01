import Foundation
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Reading the Mac's vitals")
struct VitalsMonitorTests {
    private actor FakeMac {
        private(set) var looks = 0
        func look() -> VitalsSample {
            looks += 1
            return VitalsSample(time: Double(looks), busyTicks: UInt64(looks) * 5, totalTicks: UInt64(looks) * 10, cores: 1, memoryUsed: 1, memoryTotal: 2)
        }
    }

    @Test func itLooksOnlyWhileThePageShows() async throws {
        let mac = FakeMac()
        let monitor = VitalsMonitor(first: .milliseconds(1), interval: .milliseconds(5)) { await mac.look() }
        #expect(await mac.looks == 0)
        monitor.setWatching(true)
        #expect(await until { monitor.ledger.count > 3 })
        #expect(monitor.ledger.reading?.cpu == 0.5)
        monitor.setWatching(false)
        // The look that was on its way is the last one.
        try await Task.sleep(for: .milliseconds(30))
        let looks = await mac.looks, count = monitor.ledger.count
        try await Task.sleep(for: .milliseconds(60))
        #expect(await mac.looks == looks)
        #expect(monitor.ledger.count == count)
    }

    /// What happened while the page was closed is not known, however short that was.
    @Test func aPageThatOpensAgainStartsEmpty() async {
        let mac = FakeMac()
        let monitor = VitalsMonitor(first: .milliseconds(1), interval: .milliseconds(5)) { await mac.look() }
        monitor.setWatching(true)
        #expect(await until { monitor.ledger.count > 3 })
        monitor.setWatching(false)
        #expect(monitor.ledger.count > 3)
        monitor.setWatching(true)
        #expect(monitor.ledger.reading == nil && monitor.ledger.count == 0 && monitor.ledger.cpu.values.isEmpty)
        monitor.setWatching(false)
    }

    @Test func sayingItTwiceStartsOneWatch() async throws {
        let mac = FakeMac()
        let monitor = VitalsMonitor(first: .milliseconds(1), interval: .seconds(60)) { await mac.look() }
        monitor.setWatching(true)
        monitor.setWatching(true)
        #expect(await until { monitor.ledger.count == 1 })
        try await Task.sleep(for: .milliseconds(40))
        #expect(await mac.looks == 2)
        monitor.setWatching(false)
    }

    /// The reading holds on to what it looks at, so that goes when the reading ends.
    @Test func itStopsWhenNobodyHasItAnyMore() async {
        var mac: FakeMac? = FakeMac()
        weak let looked = mac
        var monitor: VitalsMonitor? = VitalsMonitor(first: .milliseconds(1), interval: .milliseconds(5)) { [mac] in await mac!.look() }
        mac = nil
        monitor?.setWatching(true)
        #expect(await until { (monitor?.ledger.count ?? 0) > 1 })
        #expect(looked != nil)
        monitor = nil
        #expect(await until { looked == nil })
    }

    /// The real kernel: this very test uses the processor and memory.
    @Test func theProbeSeesThisMac() async throws {
        let probe = VitalsProbe()
        let first = await probe.look()
        let end = ContinuousClock.now + .milliseconds(200)
        var work = 0.0
        while ContinuousClock.now < end { work += sin(work) + 1 }
        #expect(work > 0)
        let second = await probe.look()
        let reading = try #require(VitalsReading(from: first, to: second))
        #expect(reading.cpu > 0)
        #expect(reading.memoryUsed > 100 << 20 && reading.memoryUsed < reading.memoryTotal)
        let me = try #require(second.processes.first { $0.key.pid == getpid() }).value
        #expect(me.path.hasPrefix("/"))
        #expect(me.memory > 1 << 20)
        let before = try #require(first.processes.first { $0.key.pid == getpid() }).value
        // At least half of the 200 ms, in seconds and not in the kernel's own unit.
        #expect(me.cpuSeconds - before.cpuSeconds > 0.1 && me.cpuSeconds - before.cpuSeconds < 20)
    }
}

@MainActor
@Suite("The warning of a hot Mac")
struct HeatSourceTests {
    @Test func itPeeksOnceAndNeedsNoPage() {
        let controller = IslandController(notch: NotchMetrics(width: 179, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        var heat = Heat.normal
        let source = HeatSource(stays: 3) { heat }
        source.start(ActivityHost(controller: controller))
        #expect(controller.model.peek == nil)
        heat = .hot
        source.look()
        #expect(controller.model.peek == HeatSource.activityID)
        source.stop()
        #expect(controller.model.activities[HeatSource.activityID] == nil)
        // A Mac that is hot already as the setting is turned on is worth a word too.
        source.start(ActivityHost(controller: controller))
        #expect(controller.model.peek == HeatSource.activityID)
        source.stop()
    }
}

@MainActor
@Suite("The line of a meter")
struct TraceStripTests {
    private let bounds = CGRect(x: 0, y: 0, width: 100, height: 20)

    @Test func theNewestValueIsAtTheRight() {
        let path = TraceView.path(of: [0, 0.5, 1], in: bounds, step: 2)
        #expect(path.currentPoint == CGPoint(x: 100, y: 20))
        #expect(path.boundingBoxOfPath.minX == 96)
    }

    @Test func theCurveStaysBetweenItsValues() {
        let box = TraceView.path(of: [0.4, 0.9, 0.1, 0.9, 0.1, 7, -3], in: bounds, step: 10).boundingBoxOfPath
        #expect(box.minY >= 0 && box.maxY <= 20)
    }

    @Test func oneValueIsNoLine() {
        #expect(TraceView.path(of: [0.4], in: bounds, step: 2).isEmpty)
    }
}
