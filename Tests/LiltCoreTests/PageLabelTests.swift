import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func generic(_ id: String, _ content: GenericContent) -> Activity {
    Activity(id: ActivityID(id), source: "external:cli", priority: .active, content: .generic(content), startedAt: t0)
}

@Suite("Page labels")
struct PageLabelTests {
    /// The tester's three headers: a hammer with progress, a countdown, and a download with a
    /// subtitle and progress. Each is named by its own title, whatever else it shows.
    @Test func everyGenericActivityIsNamedByItsTitle() {
        let build = generic("build", GenericContent(title: "Building Lilt", symbol: "hammer.fill", progress: 0.4))
        let pizza = generic("pizza", GenericContent(title: "Pizza arrives", symbol: "fork.knife", countdownTo: t0.addingTimeInterval(1500)))
        let download = generic("download", GenericContent(title: "Downloading", subtitle: "macOS 27.1 · 2.1 GB",
                                                          symbol: "arrow.down.circle.fill", progress: 0.3))
        let plain = generic("plain", GenericContent(title: "Playing through AirPods", symbol: "airpods"))
        for (activity, title, symbol) in [(build, "Building Lilt", "hammer.fill"), (pizza, "Pizza arrives", "fork.knife"),
                                          (download, "Downloading", "arrow.down.circle.fill"),
                                          (plain, "Playing through AirPods", "airpods")] {
            let label = PageLabel(page: .activity(activity.id), activity: activity)
            #expect(label.title == title)
            #expect(label.symbol == symbol)
        }
    }

    @Test func builtInPagesAreNamedByWhatTheyAre() {
        let timer = Activity(id: "timer.1", source: "timer", priority: .active,
                             content: .timer(TimerContent(label: "Tea", duration: 180, endsAt: t0.addingTimeInterval(180))), startedAt: t0)
        let unnamed = Activity(id: "timer.2", source: "timer", priority: .active,
                               content: .timer(TimerContent(label: "", duration: 60, endsAt: t0.addingTimeInterval(60))), startedAt: t0)
        let music = Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                             content: .nowPlaying(NowPlayingContent(title: "Song", artist: "Artist", isPlaying: true, elapsedAnchor: t0)), startedAt: t0)
        let battery = Activity(id: "battery", source: "battery", priority: .active,
                               content: .battery(BatteryContent(level: 0.5, isCharging: true, isPluggedIn: true, event: .chargingStarted)), startedAt: t0)
        let shelf = Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                             content: .shelf(ShelfContent(items: [])), startedAt: t0)
        #expect(PageLabel(page: .activity(timer.id), activity: timer).title == "Tea")
        #expect(PageLabel(page: .activity(unnamed.id), activity: unnamed).title == "Timer")
        #expect(PageLabel(page: .activity(music.id), activity: music).title == "Now Playing")
        // The track's title is the page body's, not the page's name.
        #expect(PageLabel(page: .activity(music.id), activity: music).title != "Song")
        #expect(PageLabel(page: .activity(battery.id), activity: battery) == PageLabel(page: .activity(battery.id), activity: battery))
        #expect(PageLabel(page: .activity(battery.id), activity: battery).title == "Battery")
        #expect(PageLabel(page: .activity(shelf.id), activity: shelf).title == "Shelf")
        #expect(PageLabel(page: .home, activity: nil).title == "Home")
        let zone = PageLabel(page: .dropZone, activity: nil)
        #expect(zone.title == "Shelf")
        #expect(zone.symbol == "tray.and.arrow.down.fill")
    }

    @Test func theHeaderAndThePageButtonsUseTheSameNames() {
        var model = IslandModel()
        let activities = [
            generic("build", GenericContent(title: "Building Lilt", symbol: "hammer.fill")),
            generic("download", GenericContent(title: "Downloading", subtitle: "2.1 GB", symbol: "arrow.down.circle.fill")),
        ]
        for activity in activities { _ = model.reduce(.upsert(activity, alert: false), now: t0) }
        let labels = PageLabel.labels(for: model)
        #expect(labels.map(\.page) == model.pages)
        #expect(Set(labels.map(\.title)) == ["Building Lilt", "Downloading", "Home"])
        // The header builds its label the same way for the page on screen.
        for label in labels {
            let id: ActivityID? = if case .activity(let id) = label.page { id } else { nil }
            #expect(PageLabel(page: label.page, activity: id.flatMap { model.activities[$0] }) == label)
        }
    }
}

@Suite("Header label width")
struct HeaderLabelWidthTests {
    private let notch = NotchMetrics(width: 179, height: 32, hasNotch: true)

    @Test(arguments: OpenSize.allCases)
    func theLabelRunsToThePageButtons(size: OpenSize) {
        for metrics in [notch, NotchMetrics.simulated(menuBarHeight: 24)] {
            for template in IslandLayout.templates {
                let width = IslandLayout.expandedSize(for: template, notch: metrics, openSize: size).width
                for pages in 0...8 {
                    let inset = 22.0
                    let label = IslandLayout.headerLabelWidth(pageWidth: width, pageCount: pages, notch: metrics, openSize: size, inset: inset)
                    let row = IslandLayout.pageButtonRow(pageWidth: width, pageCount: pages, notch: metrics, openSize: size)
                    let end = row.lowerBound - IslandLayout.pageButtonNotchClearance
                    #expect(label == max(0, end - inset))
                    #expect(inset + label <= width + 1e-9)
                }
            }
        }
    }

    @Test func atTheStandardSizeAGenericPageUsesTheFreeWidth() {
        // The tester's page: 390 pt wide beside a 179 pt notch, six pages (four buttons).
        // The old label stopped at the wing, 83.5 pt, and "Downloading" read "Download…".
        // The label now runs from the 22 pt inset to 8 pt before the buttons: 276 pt.
        let label = IslandLayout.headerLabelWidth(pageWidth: 390, pageCount: 6, notch: notch, inset: 22)
        #expect(label == 276)
        #expect(label > 250)
    }

    @Test func theWidthIsNeverNegative() {
        let wide = NotchMetrics(width: 400, height: 32, hasNotch: true)
        #expect(IslandLayout.headerLabelWidth(pageWidth: 300, pageCount: 3, notch: wide, inset: 22) >= 0)
        #expect(IslandLayout.headerLabelWidth(pageWidth: 390, pageCount: 2, notch: notch, inset: 10_000) == 0)
    }
}
