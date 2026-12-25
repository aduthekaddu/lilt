import AppKit
import SwiftUI
import Testing
@testable import Lilt

/// The colour a cover lends to the bars, the scrubber and its own glow.
@MainActor
@Suite("Artwork tint")
struct ArtworkTintTests {
    /// Covers made of the given colours, in upright bands of equal width.
    static let colourless: [(name: String, bands: [[Int]])] = [
        ("black", [[0, 0, 0]]),
        ("grey", [[128, 128, 128]]),
        ("white", [[255, 255, 255]]),
        ("black and white", [[0, 0, 0], [255, 255, 255]]),
        // A black-and-white photograph saved as a JPEG: its darkest parts are not quite neutral.
        ("black and white, with noise in the black", [[6, 2, 2], [200, 200, 200]]),
        ("a warm grey", [[196, 190, 184]]),
    ]

    @Test(arguments: colourless.indices)
    func aCoverWithoutColourGetsANeutralTint(_ index: Int) throws {
        let cover = Self.colourless[index]
        let tint = try Self.tint(of: cover.bands)
        #expect(tint.saturationComponent < 0.01, "\(cover.name)")
        #expect(tint.brightnessComponent > 0.8, "\(cover.name): the tint has to read on black")
    }

    static let coloured: [(name: String, bands: [[Int]], hue: Double)] = [
        ("red", [[200, 30, 30]], 0),
        ("dark blue", [[10, 10, 60]], 2.0 / 3),
        ("a soft green", [[190, 220, 190]], 1.0 / 3),
        ("mostly grey with a blue band", [[90, 90, 90], [230, 230, 230], [30, 30, 180], [128, 128, 128]], 2.0 / 3),
    ]

    @Test(arguments: coloured.indices)
    func aCoverWithColourLendsItsHue(_ index: Int) throws {
        let cover = Self.coloured[index]
        let tint = try Self.tint(of: cover.bands)
        let apart = abs(Double(tint.hueComponent) - cover.hue)
        #expect(min(apart, 1 - apart) < 0.03, "\(cover.name)")
        #expect(tint.saturationComponent > 0.4, "\(cover.name)")
        #expect(tint.brightnessComponent > 0.8, "\(cover.name): the tint has to read on black")
    }

    private static func tint(of bands: [[Int]]) throws -> NSColor {
        let side = 64
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let width = side / bands.count
        for (index, rgb) in bands.enumerated() {
            let parts = rgb.map { CGFloat($0) / 255 }
            context.setFillColor(CGColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1))
            context.fill(CGRect(x: index * width, y: 0, width: width, height: side))
        }
        let image = NSImage(cgImage: try #require(context.makeImage()), size: NSSize(width: side, height: side))
        return try #require(NSColor(ArtworkProvider.tint(of: image)).usingColorSpace(.sRGB))
    }
}
