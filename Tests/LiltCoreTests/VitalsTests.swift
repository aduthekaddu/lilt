import Foundation
import LiltCore
import Testing

private let gb: UInt64 = 1 << 30
private let english = Locale(identifier: "en_US")

private func sample(at time: Double, busy: UInt64 = 0, total: UInt64 = 0, cores: Int = 10, memory: UInt64 = 8 * gb, down: UInt64 = 0, up: UInt64 = 0,
                    _ processes: [(pid: Int32, start: UInt64, path: String, seconds: Double, memory: UInt64)] = []) -> VitalsSample {
    VitalsSample(time: time, busyTicks: busy, totalTicks: total, cores: cores, memoryUsed: memory, memoryTotal: 16 * gb, bytesIn: down, bytesOut: up,
                 processes: Dictionary(uniqueKeysWithValues: processes.map { (.init(pid: $0.pid, start: $0.start), .init(path: $0.path, cpuSeconds: $0.seconds, memory: $0.memory)) }))
}

@Suite("The Mac's vitals, between two looks")
struct VitalsReadingTests {
    @Test func aFigureIsWhatHappenedBetweenTwoLooks() throws {
        let reading = try #require(VitalsReading(from: sample(at: 10, busy: 5000, total: 20_000, down: 1_000_000, up: 500_000),
                                                 to: sample(at: 12, busy: 5500, total: 22_000, down: 5_000_000, up: 600_000)))
        #expect(reading.cpu == 0.25)
        #expect(reading.download == 2_000_000)
        #expect(reading.upload == 50_000)
        #expect(reading.memoryShare == 0.5)
    }

    @Test func twoLooksAtOnceSayNothing() {
        #expect(VitalsReading(from: sample(at: 10, total: 10), to: sample(at: 10.01, total: 20)) == nil)
        #expect(VitalsReading(from: sample(at: 10, total: 10), to: sample(at: 11, total: 10)) == nil)
    }

    /// Wi-Fi was turned off, and took its count with it.
    @Test func aNetworkThatWentAwayIsNoTraffic() throws {
        let reading = try #require(VitalsReading(from: sample(at: 1, total: 0, down: 900, up: 900), to: sample(at: 2, total: 100, down: 10, up: 10)))
        #expect(reading.download == 0)
        #expect(reading.upload == 0)
    }

    @Test func anAppIsAllItsHelpers() throws {
        let browser = "/Applications/Browser.app/Contents"
        let helper = "\(browser)/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper"
        let reading = try #require(VitalsReading(
            from: sample(at: 0, busy: 0, total: 0, [(1, 1, "\(browser)/MacOS/Browser", 100, gb), (2, 1, helper, 50, gb), (3, 1, "/usr/bin/make", 7, 5)]),
            to: sample(at: 1, busy: 400, total: 1000, [(1, 1, "\(browser)/MacOS/Browser", 101, gb), (2, 1, helper, 51, 2 * gb), (3, 1, "/usr/bin/make", 7.5, 5)])))
        let top = reading.top(3, by: .cpu)
        #expect(top.map(\.name) == ["Browser", "macOS", "make"])
        // Two seconds of the ten that ten cores have in one.
        #expect(abs(top[0].cpu - 0.2) < 1e-9)
        #expect(top[0].memory == 3 * gb)
        #expect(top[0].isApp && !top[2].isApp)
        // What no program of the user accounts for is the system's, so the list adds up to the meter.
        #expect(abs(top[1].cpu - 0.15) < 1e-9)
        #expect(abs(reading.apps.reduce(0) { $0 + $1.cpu } - reading.cpu) < 1e-9)
    }

    /// The number of a program that ended goes to another one.
    @Test func aNewProgramWithAnOldNumberStartsFromNothing() throws {
        let reading = try #require(VitalsReading(from: sample(at: 0, [(9, 1, "/bin/old", 500, 1)]), to: sample(at: 1, busy: 50, total: 1000, [(9, 2, "/bin/new", 0.5, 1)])))
        #expect(abs(try #require(reading.apps.first { $0.name == "new" }).cpu - 0.05) < 1e-9)
    }

    @Test func theRankingFollowsTheMeter() throws {
        let reading = try #require(VitalsReading(from: sample(at: 0, [(1, 1, "/bin/busy", 0, 1), (2, 1, "/bin/big", 0, gb)]),
                                                 to: sample(at: 1, busy: 100, total: 1000, [(1, 1, "/bin/busy", 1, 1), (2, 1, "/bin/big", 0, gb)])))
        #expect(reading.top(1, by: .cpu).map(\.name) == ["busy"])
        #expect(reading.top(1, by: .memory).map(\.name) == ["big"])
    }
}

@Suite("The vitals page's figures")
struct VitalsLedgerTests {
    private func ledger(_ samples: some Sequence<VitalsSample>) -> VitalsLedger {
        var ledger = VitalsLedger()
        for sample in samples { ledger.take(sample) }
        return ledger
    }

    /// Everything since the Mac started would look like a huge download in the next reading.
    @Test func aLookWithoutTheNetworkIsNoSpike() {
        var broken = sample(at: 2, busy: 1, total: 20)
        (broken.bytesIn, broken.bytesOut) = (nil, nil)
        let ledger = ledger([sample(at: 1, total: 10, down: 9_000_001_000, up: 1_000_000_000), broken]
            + (3...6).map { sample(at: Double($0), busy: UInt64($0), total: UInt64($0) * 10, down: 9_000_000_000 + UInt64($0) * 1000, up: 1_000_000_000) })
        #expect(ledger.count == 5)
        #expect(ledger.download.values.max().map { $0 <= 1000 } == true)
        #expect(ledger.download.values.last == 1000)
        #expect(ledger.upload.values.max() == 0)
    }

    /// The page is laid out for what the Mac has before there are any figures, and also after it was closed.
    @Test func whatTheMacHasIsKnownFromTheFirstLook() {
        var ledger = VitalsLedger()
        #expect(ledger.hasGraphics && ledger.hasBattery)
        ledger.take(sample(at: 1, total: 10))
        #expect(ledger.reading == nil && !ledger.hasGraphics && !ledger.hasBattery)
        ledger.take(sample(at: 2, busy: 5, total: 20))
        ledger.startAgain()
        #expect(ledger.reading == nil && ledger.count == 0 && !ledger.hasGraphics && !ledger.hasBattery)
        // A hole in the figures empties it too.
        ledger.take(sample(at: 10, total: 30))
        ledger.take(sample(at: 100, total: 40))
        #expect(!ledger.hasGraphics && !ledger.hasBattery)
        var full = sample(at: 101, total: 50)
        (full.gpu, full.power) = (0.2, PowerFacts(load: 5, battery: -5, isPluggedIn: false))
        ledger.take(full)
        #expect(ledger.hasGraphics && ledger.hasBattery)
    }

    @Test func itNeedsTwoLooks() {
        #expect(ledger([sample(at: 1, total: 10)]).reading == nil)
        let two = ledger([sample(at: 1, total: 10), sample(at: 2, busy: 5, total: 20)])
        #expect(two.reading?.cpu == 0.5)
        #expect(two.count == 1)
    }

    @Test func itKeepsTheLastMinute() {
        let long = ledger((0...100).map { sample(at: Double($0), busy: UInt64($0 * $0), total: UInt64($0 * 1000)) })
        #expect(long.cpu.values.count == VitalsTrace.capacity)
        #expect(long.cpu.values.last == 0.197)
        #expect(long.count == 100)
    }

    /// The page was closed for a while. A line through the hole would show what nobody measured.
    @Test func afterAHoleItStartsAgain() {
        var ledger = ledger([sample(at: 1, total: 10), sample(at: 2, total: 20), sample(at: 3, total: 30)])
        ledger.take(sample(at: 60, total: 600))
        #expect(ledger.reading == nil)
        #expect(ledger.cpu.values.isEmpty)
        ledger.take(sample(at: 61, busy: 5, total: 610))
        #expect(ledger.reading?.cpu == 0.5)
    }

    /// The kernel counts ticks in 32 bits, which are full after weeks.
    @Test func aCounterThatStartsFromZeroStopsNothing() {
        let after = ledger([sample(at: 1, busy: 900, total: 1000), sample(at: 2, busy: 3, total: 10), sample(at: 3, busy: 8, total: 20)])
        #expect(after.reading?.cpu == 0.5)
    }

    /// A reading covers the last three seconds, so one busy second does not throw the ranking about.
    @Test func anAppsShareFollowsSlowly() throws {
        func look(_ time: Double, _ seconds: Double) -> VitalsSample { sample(at: time, busy: UInt64(time * 500), total: UInt64(time * 1000), [(1, 1, "/bin/work", seconds, 1)]) }
        let ledger = ledger([look(1, 0), look(2, 0), look(3, 5)])
        let share = try #require(ledger.reading?.apps.first { $0.name == "work" }).cpu
        #expect(share > 0.1 && share < 0.3)
    }

    /// It rests now, and so does the meter above the list. An app cannot use more than all of them together.
    @Test func theAppsAddUpToTheMeterAlsoWhenOneHasGoneQuiet() throws {
        func look(_ time: Double, busy: UInt64, _ seconds: Double) -> VitalsSample { sample(at: time, busy: busy, total: UInt64(time * 1000), [(1, 1, "/bin/work", seconds, 1)]) }
        for looks in 3...7 {
            let ledger = ledger([look(1, busy: 0, 0), look(2, busy: 500, 5), look(3, busy: 1000, 10), look(4, busy: 1050, 10), look(5, busy: 1100, 10),
                                 look(6, busy: 1150, 10), look(7, busy: 1200, 10)].prefix(looks))
            let reading = try #require(ledger.reading)
            #expect(abs(reading.apps.reduce(0) { $0 + $1.cpu } - reading.cpu) < 1e-9, "after \(looks) looks")
        }
    }

    @Test func aFewBytesDoNotLookLikeADownload() {
        #expect(VitalsTrace([10, 20]).scaled(floor: 200) == [0.05, 0.1])
        #expect(VitalsTrace([100, 400]).scaled(floor: 200) == [0.25, 1])
    }
}

@Suite("Numbers and their units")
struct QuantityTests {
    @Test(arguments: [(0.0, "0%"), (0.004, "0%"), (0.255, "26%"), (1.7, "100%"), (-1.0, "0%")] as [(Double, String)])
    func shares(share: Double, text: String) { #expect(Quantity.percent(share).text == text) }

    @Test(arguments: [(UInt64(0), "0 KB"), (300 << 20, "300 MB"), ((1 << 30) - 1, "1.0 GB"), (12_884_901_888, "12.0 GB"), (3 << 40, "3.0 TB")] as [(UInt64, String)])
    func memory(bytes: UInt64, text: String) { #expect(Quantity.memory(bytes, locale: english).text == text) }

    @Test(arguments: [(0.0, "0 KB/s"), (42_400, "42 KB/s"), (999_700, "1.0 MB/s"), (1_440_000, "1.4 MB/s"), (12_600_000, "13 MB/s"), (5e12, "5000 GB/s")] as [(Double, String)])
    func speeds(bytes: Double, text: String) { #expect(Quantity.speed(bytes, locale: english).text == text) }

    @Test func wattsHaveNoSign() {
        #expect(Quantity.watts(-8.24, locale: english).text == "8.2 W")
        #expect(Quantity.watts(32.7, locale: Locale(identifier: "de_DE")).text == "33 W")
        #expect(Quantity.watts(6.5, locale: Locale(identifier: "de_DE")).text == "6,5 W")
    }
}

@Suite("When a hot Mac is worth a word")
struct HeatWatchTests {
    @Test func onceAsItGetsHotAndOnceAsItGetsTooHot() {
        var watch = HeatWatch()
        let said = [Heat.normal, .warm, .hot, .warm, .hot, .critical, .hot, .critical, .normal, .hot].map { watch.changed(to: $0) }
        #expect(said == [false, false, true, false, false, true, false, false, false, true])
    }

    @Test func theKernelsWords() {
        #expect(MemoryPressure(level: 1) == .normal)
        #expect(MemoryPressure(level: 2) == .high)
        #expect(MemoryPressure(level: 4) == .critical)
        #expect(Heat(.serious) == .hot)
    }

    @Test func theBatterysHealthComesFromTheReport() {
        let report = #"{"SPPowerDataType":[{"_name":"spbattery_information","sppower_battery_health_info":{"sppower_battery_cycle_count":169,"sppower_battery_health_maximum_capacity":"98%"}}]}"#
        #expect(BatteryReport.health(in: Data(report.utf8)) == 0.98)
        #expect(BatteryReport.health(in: Data("{}".utf8)) == nil)
        #expect(BatteryReport.health(in: Data()) == nil)
    }
}

@Suite("The vitals page in the island")
struct VitalsPageTests {
    private let now = Date(timeIntervalSinceReferenceDate: 0)
    private let vitals = Activity(id: IslandModel.vitalsID, source: "vitals", priority: .background, content: .vitals, startedAt: .distantPast)

    @Test func theClosedIslandNeverShowsIt() {
        var model = IslandModel()
        _ = model.reduce(.upsert(vitals, alert: false), now: now)
        #expect(model.presentation == .dormant)
        #expect(model.pages == [.activity(IslandModel.vitalsID), .home])
        #expect(!model.showsPage(of: IslandModel.vitalsID))
    }

    /// The figures are read only while this is true.
    @Test func itShowsOnlyWhileItsPageIsOpen() {
        var model = IslandModel()
        _ = model.reduce(.upsert(vitals, alert: false), now: now)
        _ = model.reduce(.command(.expand), now: now)
        #expect(!model.showsPage(of: IslandModel.vitalsID))
        _ = model.reduce(.selectPage(.activity(IslandModel.vitalsID)), now: now)
        #expect(model.showsPage(of: IslandModel.vitalsID))
        _ = model.reduce(.suppress(.asleep, true), now: now)
        #expect(!model.showsPage(of: IslandModel.vitalsID))
        _ = model.reduce(.suppress(.asleep, false), now: now)
        _ = model.reduce(.command(.collapse), now: now)
        #expect(!model.showsPage(of: IslandModel.vitalsID))
    }
}
