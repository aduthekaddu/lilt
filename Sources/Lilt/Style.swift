import AppKit
import LiltCore
import SwiftUI

enum LiltStyle {
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.62)
    static let tertiary = Color.white.opacity(0.36)
    static let track = Color.white.opacity(0.16)
    static let wingPadding: CGFloat = 11

    static let timer = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let charging = Color(red: 0.24, green: 0.86, blue: 0.36)
    static let warning = Color(red: 1.0, green: 0.29, blue: 0.26)
    static let lowPower = Color(red: 1.0, green: 0.8, blue: 0.0)
    static let defaultAccent = Color(red: 0.36, green: 0.62, blue: 1.0)

    static func accent(_ rgb: ActivityColor?) -> Color {
        guard let rgb else { return defaultAccent }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    static let monoDigits = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
}

/// Actions the expanded island can take on behalf of the user. Sources register handlers;
/// views only know these verbs.
@MainActor
final class IslandActions {
    var startTimer: (TimeInterval, String) -> Void = { _, _ in }
    var toggleTimer: (ActivityID) -> Void = { _ in }
    var extendTimer: (ActivityID, TimeInterval) -> Void = { _, _ in }
    var endActivity: (ActivityID) -> Void = { _ in }
    var media: (MediaCommand) -> Void = { _ in }
    var removeShelfItem: (String) -> Void = { _ in }
    var clearShelf: () -> Void = {}
    var revalidateShelf: () -> Void = {}
    var openSettings: () -> Void = {}
    /// Pops up a menu of these pages at the pointer, marking the current one.
    var showPageMenu: ([PageLabel], ExpandedPage) -> Void = { _, _ in }
}

enum MediaCommand: Equatable {
    case togglePlayPause, next, previous, seek(TimeInterval)
}

private struct IslandActionsKey: EnvironmentKey {
    static let defaultValue: IslandActions? = nil
}

private struct ArtworkProviderKey: EnvironmentKey {
    static let defaultValue: ArtworkProvider? = nil
}

extension EnvironmentValues {
    var islandActions: IslandActions? {
        get { self[IslandActionsKey.self] }
        set { self[IslandActionsKey.self] = newValue }
    }

    var artwork: ArtworkProvider? {
        get { self[ArtworkProviderKey.self] }
        set { self[ArtworkProviderKey.self] = newValue }
    }
}

/// Holds decoded artwork outside the model so activities stay small and comparable.
@MainActor @Observable
final class ArtworkProvider {
    private(set) var images: [String: NSImage] = [:]
    private(set) var tints: [String: Color] = [:]

    func store(_ image: NSImage, for id: String) {
        images = [id: image]
        tints = [id: Self.tint(of: image)]
    }

    func image(_ id: String?) -> NSImage? { id.flatMap { images[$0] } }
    func tint(_ id: String?) -> Color? { id.flatMap { tints[$0] } }

    /// A vivid colour from the artwork for bars and progress: the average of the 8×8
    /// thumbnail, lifted in saturation and brightness so it reads on black.
    static func tint(of image: NSImage) -> Color {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return LiltStyle.defaultAccent }
        let size = 8
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return LiltStyle.defaultAccent }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
        var best: (score: Double, r: Double, g: Double, b: Double) = (-1, 0.36, 0.62, 1)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC == 0 ? 0 : (maxC - minC) / maxC
            let score = saturation * 0.7 + maxC * 0.3
            if score > best.score { best = (score, r, g, b) }
        }
        let ns = NSColor(srgbRed: best.r, green: best.g, blue: best.b, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        ns.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(1, max(0.45, saturation)), brightness: max(0.82, brightness))
    }
}

/// `@State` is a macro in the macOS 27 SDK whose plugin ships only with Xcode. The wrapper
/// type is unchanged, so views use it through this alias and build with the Command Line Tools.
typealias LocalState = SwiftUI.State
