import AppKit
import LiltCore
import LiltletKit
import SwiftUI
@testable import Connection
@testable import Lilt
@testable import WorldClock

extension GalleryScene {
    private static func liltlet(_ name: String, _ page: LiltletPage, look: Look? = nil, accent: ActivityColor? = nil) -> GalleryScene {
        let id = LiltletPage.activityID(page.manifest.id)
        return GalleryScene(name: "liltlet-" + name, look: look ?? .open(id)) { rig in
            rig.host.upsert(Activity(id: id, source: LiltletPage.source, priority: page.live == nil ? .background : .ambient, content: .liltlet(page), startedAt: rig.clock), alert: false)
        }
    }

    private static func page(_ id: String, _ name: String, _ symbol: String, _ accent: String, _ card: LiltletCard?) -> LiltletPage {
        LiltletPage(manifest: LiltletManifest(id: id, name: name, detail: "Comes with Lilt", symbol: symbol, accent: accent, run: [id]), card: card.map(\.withKnownSymbols), status: card == nil ? .starting : .ready, cards: 60)
    }

    private static func clock(_ cities: [String], shift: Double = 0, uses24Hours: Bool = false) -> LiltletPage {
        let now = Date(timeIntervalSince1970: 1_798_880_640), home = TimeZone(identifier: "Asia/Kolkata")!
        let clock = WorldClock(cities: cities.compactMap(City.find), shift: shift, now: now, home: home, locale: Locale(identifier: uses24Hours ? "en_GB" : "en_US"), uses24Hours: uses24Hours)
        return page("world-clock", "World Clock", "globe.desk.fill", "#7FB4FF", clock.card)
    }

    private static func connection(_ rounds: Int, _ delay: (Int) -> Double?) -> LiltletPage {
        var connection = Connection()
        for round in 0..<rounds { connection.add((0..<3).map { place in delay(round).map { $0 + Double(place) * 0.0031 } }) }
        return page("connection", "Connection", "wifi", "#5BE0A5", connection.card)
    }

    static let liltlets: [GalleryScene] = [
        liltlet("tea", .tea),
        liltlet("tea-waiting", LiltletPage.tea.with { $0.waiting = .target(.press("add")) }),
        liltlet("tea-refused", LiltletPage.tea.with { $0.refusal = .init(input: "name", reason: "That is a coffee", count: 1) }),
        liltlet("failed", .failed),
        liltlet("changed", LiltletPage.tea.with { ($0.status, $0.card) = (.failed(.changed), nil) }),
        liltlet("starting", LiltletPage.tea.with { ($0.status, $0.card) = (.starting, nil) }),
        liltlet("long", LiltletPage.tea.with {
            $0.card = LiltletCard(title: String(repeating: "A long title ", count: 5), subtitle: String(repeating: "and a longer line below ", count: 4), value: "1,234.56 kg",
                                  body: [.gauges((0..<4).map { LiltletGauge(label: "A long label \($0)", value: Double($0) / 3, text: "1,234 km/h") }),
                                         .rows([LiltletRow(title: String(repeating: "row ", count: 20), detail: String(repeating: "detail ", count: 8), value: "a value of some size")]),
                                         .buttons((0..<4).map { LiltletButton("A very long button \($0)", id: "\($0)") })])
        }),
        liltlet("clock", clock(["San Francisco", "London", "Tokyo"])),
        liltlet("clock-later", clock(["San Francisco", "New York", "London", "Berlin"], shift: 7, uses24Hours: true)),
        liltlet("clock-many", clock(["San Francisco", "New York", "São Paulo", "London", "Berlin", "Dubai", "Singapore", "Tokyo"])),
        liltlet("clock-none", clock([])),
        liltlet("connection", connection(60) { 0.018 + abs(sin(Double($0) * 1.7)) * 0.006 + ($0 % 17 == 0 ? 0.02 : 0) }),
        liltlet("connection-poor", connection(40) { $0 % 6 == 0 ? nil : 0.12 + abs(sin(Double($0))) * 0.2 }),
        liltlet("connection-none", connection(12) { $0 < 8 ? 0.02 : nil }),
        liltlet("live-text", LiltletPage.tea.with { $0.card?.live = LiltletLive(text: "3m") }, look: .compact),
        liltlet("live-ring", LiltletPage.tea.with { $0.card?.live = LiltletLive(symbol: "timer", progress: 0.7) }, look: .compact),
    ]

    /// The page in Settings, and the sheet before one is switched on for the first time.
    static func drawLiltletSettings(to folder: URL) async throws {
        let house = LiltletHouse()
        try house.add("tea-time", name: "Tea Time", detail: "Counts your cups, and says when it is enough", script: "")
        try house.add("branches", name: "Branches", detail: "What changed in your projects", access: ["internet": true, "folders": ["~/Projects", "~/Notes"], "stays": true], script: "")
        let broken = try house.add("trains", name: "Trains", script: "")
        try Data(#"{"lilt":1,"id":"trains"}"#.utf8).write(to: broken.appendingPathComponent(LiltletManifest.fileName))
        let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Liltlets")
        let source = LiltletSource(bundled: bundled, support: house.support), controller = IslandController(notch: GalleryTests.notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        source.start(ActivityHost(controller: controller))
        await until { source.folders.count == 5 }
        for folder in source.folders where ["world-clock", "tea-time"].contains(folder.id) { source.set(folder, on: true) }
        for isDark in [false, true] {
            let look = NSAppearance(named: isDark ? .darkAqua : .aqua), name = isDark ? "dark" : "light"
            func finish(_ view: some View) -> some View { view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, isDark ? .dark : .light) }
            let page = finish(LiltletSettings(preferences: Preferences(defaults: MemoryDefaults(), macReducesMotion: false), source: source).formStyle(.grouped))
            try await draw(page, canvas: CGSize(width: 540, height: 860), to: folder.appendingPathComponent("liltlet-settings-\(name).png"), appearance: look)
            for (id, asks) in [("branches", true), ("world-clock", true), ("tea-time", false)] {
                guard let one = source.folders.first(where: { $0.id == id }) else { continue }
                let sheet = finish(LiltletSheet(folder: one, standing: asks ? .new : .on, asks: asks, turnOn: {}, remove: {}, close: {}))
                try await draw(sheet, canvas: NSHostingView(rootView: sheet).fittingSize, to: folder.appendingPathComponent("liltlet-sheet-\(id)-\(name).png"), appearance: look)
            }
        }
        source.stop()
    }
}
