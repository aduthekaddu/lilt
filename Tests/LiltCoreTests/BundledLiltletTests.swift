import Foundation
import LiltletKit
import Testing
@testable import Connection
@testable import LiltCore
@testable import WorldClock

@Suite("The Liltlets that come with Lilt")
struct BundledLiltletTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Liltlets")

    @Test func theirManifestsAreInOrder() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(names == ["connection", "world-clock"])
        for name in names {
            let (manifest, unknown) = try LiltletManifest.readAll(Data(contentsOf: Self.folder.appendingPathComponent(name).appendingPathComponent(LiltletManifest.fileName)))
            #expect(manifest.id == name && manifest.run == [name] && unknown.isEmpty)
            #expect(manifest.access.folders.isEmpty && !manifest.access.stays)
        }
    }

    /// Whatever they show, Lilt can read it, and it is not too tall.
    private func expectReads(_ card: LiltletCard, _ comment: Comment) throws {
        #expect(try LiltletMessage.read(LiltletMessage.card(card).line) == .card(card), comment)
    }

    // MARK: - World Clock

    private static func clock(_ cities: [String], home: String = "Asia/Kolkata", at time: String = "2027-01-02T04:24:00Z", shift: Double = 0) throws -> WorldClock {
        WorldClock(cities: cities.compactMap(City.find), shift: shift, now: try Date(time, strategy: .iso8601), home: try #require(TimeZone(identifier: home)), locale: Locale(identifier: "en_US"), uses24Hours: true)
    }

    @Test(arguments: [("san fran", "San Francisco", "America/Los_Angeles"), ("SAO PAULO", "Sao Paulo", "America/Sao_Paulo"), ("munchen", "München", "Europe/Berlin"),
                      (" new  delhi ", "New Delhi", "Asia/Kolkata"), ("tok", "Tokyo", "Asia/Tokyo"), ("Goa", "Goa", "Asia/Kolkata"), ("rio", "Rio de Janeiro", "America/Sao_Paulo")])
    func aCityIsFoundHoweverItIsTyped(words: String, name: String, zone: String) {
        #expect(City.find(words) == City(name: name, zone: zone))
    }

    @Test(arguments: ["", "  ", "x", "Atlantis", "GMT"]) func whatIsNoCityIsNotFound(words: String) { #expect(City.find(words) == nil) }

    @Test func everyCityHasAClock() {
        for name in ["Geneva", "Bali", "Doha", "Kraków", "Québec", "Hawaii", "Kathmandu", "Ho Chi Minh City"] { #expect(City.find(name).flatMap { TimeZone(identifier: $0.zone) } != nil, "\(name)") }
    }

    @Test func itSaysTheTimeTheDayAndHowFarApart() throws {
        let card = try Self.clock(["San Francisco", "Tokyo", "London"]).card
        #expect((card.title, card.value) == ("Kolkata", "09:54"))
        guard case .rows(let rows) = card.body[1].kind else { Issue.record("no rows"); return }
        #expect(rows.map(\.value) == ["20:24", "13:24", "04:24"])
        #expect(rows.map(\.detail) == ["Yesterday, −13:30", "+3:30", "−5:30"])
        #expect(rows.map(\.symbol) == ["sunset.fill", "sun.max.fill", "moon.stars.fill"])
    }

    @Test func theBestHourIsOneWhenAllAreAwake() throws {
        // London's afternoon is New York's morning.
        let clock = try Self.clock(["New York"], home: "Europe/London", at: "2027-01-04T07:10:00Z")
        #expect(clock.bestTime == (try Date("2027-01-04T14:00:00Z", strategy: .iso8601)))
        var later = clock
        later.press("best")
        #expect(later.card.value == "14:00")
        #expect(later.bestTime == clock.bestTime, "Looking at another hour changes no advice")
        #expect(try Self.clock(["New York"], home: "Europe/London", at: "2027-01-04T15:00:00Z").bestTime == nil, "It is a good hour now")
        guard case .chart(let chart) = try Self.clock(["San Francisco", "London", "Tokyo"]).card.body[0].kind else { Issue.record("no chart"); return }
        #expect(chart.text?.hasSuffix("3 of 4 awake") == true)
    }

    @Test func citiesAreAddedOnceAndRemoved() throws {
        var clock = try Self.clock(["London"])
        #expect(clock.add("tokyo") == nil)
        #expect(clock.add("Tokyo") == "Tokyo is there already")
        #expect(clock.add("Atlantis") == "No such city here")
        #expect(clock.cities.map(\.name) == ["London", "Tokyo"])
        clock.press("remove:London")
        #expect(clock.cities.map(\.name) == ["Tokyo"])
        for city in ["Paris", "Berlin", "Rome", "Madrid", "Dubai", "Delhi", "Seoul"] { #expect(clock.add(city) == nil) }
        #expect(clock.add("Oslo") == "8 cities are the most")
    }

    @Test(arguments: 0...WorldClock.mostCities) func itsCardAlwaysFits(count: Int) throws {
        let names = ["San Francisco", "New York", "London", "Berlin", "Dubai", "Ho Chi Minh City", "Salt Lake City", "Tokyo"]
        for shift in [0, 5, -3, 26] as [Double] { try expectReads(Self.clock(Array(names.prefix(count)), shift: shift).card, "\(count) cities, \(shift) hours") }
    }

    // MARK: - Connection

    private static func connection(_ delays: [Double?]) -> Connection {
        var connection = Connection()
        for delay in delays { connection.add([delay, delay.map { $0 + 0.002 }, delay.map { $0 * 1.5 }]) }
        return connection
    }

    @Test func itsWordsFollowTheMeasurements() throws {
        let steady = [Double?](repeating: 0.02, count: 30), cases: [([Double?], Connection.Quality)] = [
            ([], .waiting), (steady, .good), (steady + [nil], .good), (steady + [nil, nil, nil], .offline), ([nil], .offline),
            ((0..<30).map { $0 % 2 == 0 ? 0.02 : 0.05 }, .fair), ([Double?](repeating: 0.3, count: 9), .slow), ((0..<30).map { $0 % 4 == 0 ? nil : 0.02 }, .slow),
        ]
        for (delays, quality) in cases {
            let connection = Self.connection(delays)
            #expect(connection.quality == quality, "\(delays.suffix(4))")
            try expectReads(connection.card, "\(quality)")
        }
    }

    @Test func itKeepsAMinuteAndOneSlowServerSaysNothing() {
        var connection = Self.connection([Double?](repeating: 0.5, count: 50))
        for _ in 0..<60 { connection.add([nil, 0.012, 0.4]) }
        #expect(connection.rounds.count == 60)
        #expect(connection.delay == 0.012)
    }
}
