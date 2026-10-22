import Foundation
import Testing
@testable import LiltCore

@Suite("Open size")
struct OpenSizeTests {
    private let notch = NotchMetrics(width: 179, height: 32, hasNotch: true)
    private let notches: [NotchMetrics] = [
        NotchMetrics(width: 179, height: 32, hasNotch: true),
        NotchMetrics(width: 185, height: 38, hasNotch: true),
        NotchMetrics(width: 300, height: 32, hasNotch: true),
        .simulated(menuBarHeight: 24),
    ]

    @Test func standardKeepsTodaysSizes() {
        let expected: [(ActivityContent.Template?, Double, Double)] = [
            // The shelf is 12 pt taller than it was so a tile can show two lines of the file's name.
            (.nowPlaying, 430, 182), (.shelf, 430, 166), (.timer, 390, 136),
            (.battery, 370, 124), (.generic, 390, 132), (nil, 390, 144),
        ]
        for (template, width, height) in expected {
            let size = IslandLayout.expandedSize(for: template, notch: notch, openSize: .standard)
            #expect(size.width == width && size.height == height, "\(String(describing: template))")
            let byDefault = IslandLayout.expandedSize(for: template, notch: notch)
            #expect(byDefault.width == size.width && byDefault.height == size.height)
        }
    }

    @Test func compactAndLargeScaleToWholePoints() {
        let compact = IslandLayout.expandedSize(for: .nowPlaying, notch: notch, openSize: .compact)
        #expect(compact.width == 387 && compact.height == 164)   // 430 × 0.9, 182 × 0.9 = 163.8
        let large = IslandLayout.expandedSize(for: .nowPlaying, notch: notch, openSize: .large)
        #expect(large.width == 482 && large.height == 204)       // 481.6, 203.84
        let timer = IslandLayout.expandedSize(for: .timer, notch: notch, openSize: .compact)
        #expect(timer.width == 351 && timer.height == 122)       // 122.4
        let battery = IslandLayout.expandedSize(for: .battery, notch: notch, openSize: .large)
        #expect(battery.width == 414 && battery.height == 139)   // 414.4, 138.88
    }

    @Test(arguments: OpenSize.allCases)
    func everyPageScalesByItsFactor(size: OpenSize) {
        for template in IslandLayout.templates {
            let base = IslandLayout.expandedSize(for: template, notch: notch, openSize: .standard)
            let scaled = IslandLayout.expandedSize(for: template, notch: notch, openSize: size)
            #expect(scaled.width == scaled.width.rounded() && scaled.height == scaled.height.rounded())
            #expect(abs(scaled.width - base.width * size.factor) <= 0.5)
            #expect(abs(scaled.height - base.height * size.factor) <= 0.5)
        }
    }

    @Test func sizesGrowFromCompactToLarge() {
        for template in IslandLayout.templates {
            let sizes = OpenSize.allCases.map { IslandLayout.expandedSize(for: template, notch: notch, openSize: $0) }
            #expect(sizes[0].width < sizes[1].width && sizes[1].width < sizes[2].width)
            #expect(sizes[0].height < sizes[1].height && sizes[1].height < sizes[2].height)
        }
    }

    @Test func aWideNotchStillLeavesRoomForAPageButton() {
        let wide = NotchMetrics(width: 330, height: 32, hasNotch: true)
        for size in OpenSize.allCases {
            for template in IslandLayout.templates {
                #expect(IslandLayout.expandedSize(for: template, notch: wide, openSize: size).width >= IslandLayout.minimumExpandedWidth(notch: wide))
            }
            #expect(IslandLayout.pageButtonSlots(notch: wide, openSize: size) >= 1)
        }
    }

    @Test func everyScaledSizeFitsTheCanvas() {
        let overshoot = 1 + MotionSystem(preset: .lively).spring(.open).overshoot
        for metrics in notches {
            for size in OpenSize.allCases {
                let layout = IslandLayout(notch: metrics, openSize: size)
                let canvas = layout.canvasSize
                for template in IslandLayout.templates {
                    let open = IslandLayout.expandedSize(for: template, notch: metrics, openSize: size)
                    #expect(open.width * overshoot + 40 <= canvas.width, "\(size) \(String(describing: template))")
                    #expect(open.height * overshoot + 30 <= canvas.height, "\(size) \(String(describing: template))")
                }
                let zone = layout.geometry(for: .expanded(page: .dropZone, activity: nil))
                #expect((zone.width + 2 * zone.topRadius) * overshoot <= canvas.width)
            }
        }
    }

    @Test func theCanvasIsTheSameForEveryOpenSize() {
        for metrics in notches {
            let canvases = OpenSize.allCases.map { IslandLayout(notch: metrics, openSize: $0).canvasSize }
            #expect(canvases.allSatisfy { $0.width == canvases[0].width && $0.height == canvases[0].height })
        }
    }

    @Test(arguments: OpenSize.allCases)
    func theLayoutOpensAtItsSize(size: OpenSize) {
        let layout = IslandLayout(notch: notch, openSize: size)
        let home = layout.geometry(for: .expanded(page: .home, activity: nil))
        let expected = IslandLayout.expandedSize(for: nil, notch: notch, openSize: size)
        #expect(home.width == expected.width && home.height == expected.height)
        let zone = layout.geometry(for: .expanded(page: .dropZone, activity: nil))
        let shelf = IslandLayout.expandedSize(for: .shelf, notch: notch, openSize: size)
        #expect(zone.width == shelf.width && zone.height == shelf.height)
        // Closed shapes do not depend on the open size.
        #expect(layout.geometry(for: .dormant) == IslandLayout(notch: notch).geometry(for: .dormant))
    }

    @Test(arguments: OpenSize.allCases)
    func pageButtonsNeverReachTheNotch(size: OpenSize) {
        for notchWidth in [150.0, 179, 230, 300] {
            let metrics = NotchMetrics(width: notchWidth, height: 32, hasNotch: true)
            for template in IslandLayout.templates {
                let width = IslandLayout.expandedSize(for: template, notch: metrics, openSize: size).width
                for pages in 1...12 {
                    let row = IslandLayout.pageButtonRow(pageWidth: width, pageCount: pages, notch: metrics, openSize: size)
                    #expect(row.lowerBound >= (width + notchWidth) / 2 + IslandLayout.pageButtonNotchClearance - 1e-9)
                }
            }
        }
    }

    @Test func accentHexRoundTrips() {
        let color = ActivityColor(red: 0.36, green: 0.62, blue: 1)
        #expect(color.hex == "#5C9EFF")
        #expect(ActivityColor(hex: color.hex)?.hex == "#5C9EFF")
        #expect(ActivityColor(red: 1.4, green: -1, blue: 0).hex == "#FF0000")
    }
}
