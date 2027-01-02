import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// Verifies HUDView and HeaderHUD rendering for target badges, numeric readouts, muted tinting,
/// keyboard backlight warm tinting, and VoiceOver descriptions across OpenSize scales.
@MainActor
@Suite("HUD views", .serialized)
struct HUDViewTests {
    private static let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)

    private struct Pixels {
        let width: Int
        let height: Int
        let data: [UInt8]

        func rgba(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let offset = (y * width + x) * 4
            return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        }

        /// Counts pixels in the given point rectangle (in top-left coordinates) that satisfy `predicate`.
        func count(in rect: CGRect, scale: CGFloat = 2, where predicate: (UInt8, UInt8, UInt8) -> Bool) -> Int {
            let minX = max(0, Int((rect.minX * scale).rounded(.down)))
            let maxX = min(width, Int((rect.maxX * scale).rounded(.up)))
            let minY = max(0, Int((rect.minY * scale).rounded(.down)))
            let maxY = min(height, Int((rect.maxY * scale).rounded(.up)))
            guard minX < maxX, minY < maxY else { return 0 }
            var total = 0
            for y in minY..<maxY {
                for x in minX..<maxX {
                    let p = rgba(x: x, y: y)
                    if predicate(p.r, p.g, p.b) { total += 1 }
                }
            }
            return total
        }
    }

    private func render<Content: View>(_ view: Content, size: CGSize, scale: CGFloat = 2) -> Pixels {
        _ = NSApplication.shared
        let root = view
            .frame(width: size.width, height: size.height)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.islandMotion, MotionSystem(reduceMotion: true))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let pixelWidth = Int((size.width * scale).rounded())
        let pixelHeight = Int((size.height * scale).rounded())
        var buffer = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        buffer.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: pixelWidth, height: pixelHeight,
                                    bitsPerComponent: 8, bytesPerRow: pixelWidth * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // Flip so rect.minY == 0 is the top edge of the view.
            context.translateBy(x: 0, y: CGFloat(pixelHeight))
            context.scaleBy(x: scale, y: -scale)
            hosting.layer?.render(in: context)
        }
        window.contentView = nil
        window.close()
        return Pixels(width: pixelWidth, height: pixelHeight, data: buffer)
    }

    private func spokenLabels<Content: View>(of view: Content, size: CGSize) async -> [String] {
        _ = NSApplication.shared
        let root = view
            .frame(width: size.width, height: size.height)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.islandMotion, MotionSystem(reduceMotion: true))
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = hosting
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        return await SpokenElement.all(in: hosting).map(\.words)
    }

    @Test func externalTargetRendersInLeftWingWhileBuiltInStaysClear() async {
        let airPods = HUDState(kind: .volume, level: 0.6, target: "AirPods Pro")
        let builtIn = HUDState(kind: .volume, level: 0.6, target: "MacBook Pro Speakers")
        let expandedWidth = Self.notch.width + 2 * IslandLayout.hudExpandedWing
        let plainWidth = Self.notch.width + 2 * IslandLayout.hudWing

        let withBadge = render(HUDView(hud: airPods, notch: Self.notch), size: CGSize(width: expandedWidth, height: Self.notch.height))
        let withoutBadge = render(HUDView(hud: builtIn, notch: Self.notch), size: CGSize(width: plainWidth, height: Self.notch.height))

        // Area to the right of the icon inside the left wing.
        let labelArea = CGRect(x: 36, y: 4, width: 76, height: 24)
        let litWithBadge = withBadge.count(in: labelArea) { r, g, b in r > 50 || g > 50 || b > 50 }
        let litWithoutBadge = withoutBadge.count(in: CGRect(x: 36, y: 4, width: 62, height: 24)) { r, g, b in r > 50 || g > 50 || b > 50 }
        #expect(litWithBadge > 60, "Expected target label pixels in left wing, saw \(litWithBadge).")
        #expect(litWithoutBadge == 0, "Expected built-in target to stay hidden, saw \(litWithoutBadge) pixels.")

        let spoken = await spokenLabels(of: HUDView(hud: airPods, notch: Self.notch), size: CGSize(width: expandedWidth, height: Self.notch.height))
        #expect(spoken.contains { $0.contains("Volume, AirPods Pro, 60 percent") })
    }

    @Test func percentageReadoutDrawsInTrailingWingWhenEnabled() {
        let hud = HUDState(kind: .volume, level: 0.72)
        let expandedWidth = Self.notch.width + 2 * IslandLayout.hudExpandedWing
        let withPercent = render(
            HUDView(hud: hud, notch: Self.notch).environment(\.showsHUDPercentage, true),
            size: CGSize(width: expandedWidth, height: Self.notch.height)
        )
        // Rightmost readout slot inside the trailing wing.
        let readoutRect = CGRect(x: expandedWidth - LiltStyle.wingPadding - 32, y: 4, width: 32, height: 24)
        let litReadout = withPercent.count(in: readoutRect) { r, g, b in r > 60 || g > 60 || b > 60 }
        #expect(litReadout > 40, "Expected percentage digits in trailing wing, saw \(litReadout) pixels.")
    }

    @Test func mutedVolumeUsesWarningTintAndKeyboardUsesWarmTint() {
        let muted = HUDState(kind: .volume, level: 0.5, isMuted: true)
        let keyboard = HUDState(kind: .keyboardBrightness, level: 0.75)
        let width = Self.notch.width + 2 * IslandLayout.hudWing

        let mutedPixels = render(HUDView(hud: muted, notch: Self.notch), size: CGSize(width: width, height: Self.notch.height))
        let redPixels = mutedPixels.count(in: CGRect(x: 0, y: 0, width: width, height: Self.notch.height)) { r, g, b in
            Int(r) - Int(g) > 35 && Int(r) - Int(b) > 35
        }
        #expect(redPixels > 40, "Expected warning-tinted pixels on muted HUD, saw \(redPixels).")

        let keyboardPixels = render(HUDView(hud: keyboard, notch: Self.notch), size: CGSize(width: width, height: Self.notch.height))
        let warmPixels = keyboardPixels.count(in: CGRect(x: 0, y: 0, width: width, height: Self.notch.height)) { r, _, b in
            Int(r) - Int(b) > 25 && r > 150
        }
        #expect(warmPixels > 60, "Expected warm amber-tinted pixels on keyboard backlight HUD, saw \(warmPixels).")
    }

    @Test(arguments: OpenSize.allCases)
    func headerHUDRendersTargetAndPercentageAtEveryOpenSize(openSize: OpenSize) async {
        let hud = HUDState(kind: .brightness, level: 0.75, target: "Studio Display")
        let width: CGFloat = openSize.scale(148)
        let height: CGFloat = Self.notch.height
        let view = HeaderHUD(hud: hud, width: width)
            .environment(\.islandOpenSize, openSize)
            .environment(\.showsHUDPercentage, true)

        let pixels = render(view, size: CGSize(width: width, height: height))
        let topBand = CGRect(x: 16, y: 0, width: width - 28, height: height / 2)
        let bottomBand = CGRect(x: 16, y: height / 2, width: width - 28, height: height / 2)
        #expect(pixels.count(in: topBand) { r, g, b in r > 50 || g > 50 || b > 50 } > 40)
        #expect(pixels.count(in: bottomBand) { r, g, b in r > 50 || g > 50 || b > 50 } > 40)

        let spoken = await spokenLabels(of: view, size: CGSize(width: width, height: height))
        #expect(spoken.contains { $0.contains("Brightness, Studio Display, 75 percent") })
    }
}
