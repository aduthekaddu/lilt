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
    /// The tint of a cover without colour, as bright as the darkest tint a coloured one gives.
    static let neutralTint = Color(red: 0.82, green: 0.82, blue: 0.82)

    static let rest = Color(red: 0.36, green: 0.84, blue: 0.74)
    /// Warm white-amber tint for keyboard backlight HUD feedback.
    static let keyboardGlow = Color(red: 1.0, green: 0.91, blue: 0.70)

    /// Orange, and calmer in a break between two focus blocks.
    static func tint(for timer: TimerContent) -> Color {
        switch timer.focus?.kind {
        case .shortBreak, .longBreak: rest
        case .focus, nil: LiltStyle.timer
        }
    }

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
    var renameTimer: (ActivityID, String) -> Void = { _, _ in }
    var endActivity: (ActivityID) -> Void = { _ in }
    /// Brings back the timer just stopped.
    var undoTimer: () -> Void = {}
    var media: (MediaCommand) -> Void = { _ in }
    /// Opens and closes the drawer with the words, and what is pressed in it.
    var lyrics: (LyricsSession.Input) -> Void = { _ in }
    /// Whom Lilt would ask, for the question whether it may.
    var lyricsServer = "lrclib.net"
    var openShelfItem: (ShelfItem) -> Void = { _ in }
    var showShelfItemInFinder: (ShelfItem) -> Void = { _ in }
    var removeShelfItems: ([String]) -> Void = { _ in }
    var clearShelf: () -> Void = {}
    /// Puts back the files just removed.
    var undoShelf: () -> Void = {}
    var revalidateShelf: () -> Void = {}
    var openSettings: () -> Void = {}
    /// Puts a page right behind another one, or first. The last value is the header's order until then.
    var movePage: (PageKind, PageKind?, [PageKind]) -> Void = { _, _, _ in }
    /// A light tick of the trackpad, for a user who wants any.
    var tick: () -> Void = {}
    /// Pops up a menu of these pages at the pointer, marking the current one.
    var showPageMenu: ([PageLabel], ExpandedPage) -> Void = { _, _ in }
    /// A press on one of an activity's actions; the source that owns the activity handles it.
    var performAction: (ActivityID, String) -> Void = { _, _ in }
    /// Pops up the audio output devices at the pointer.
    var showOutputMenu: () -> Void = {}
    /// Activates the app with this bundle identifier (for clicking album artwork or jumping to a terminal).
    var openApp: (String) -> Void = { _ in }
    /// What the user typed for an agent, and what it asked when they began.
    var tellAgent: (AgentRemark, AgentSessionKey, String?) -> Void = { _, _, _ in }
    var takeBackWords: (AgentSessionKey) -> Void = { _ in }
    /// Opens a file in the user's editor, at a line when it is known, for an agent that runs in this place.
    var openFile: (String, Int?, AgentPlace?) -> Void = { _, _, _ in }
    var showFile: (String) -> Void = { _ in }
    var copyText: (String) -> Void = { _ in }
    /// Goes to an app of the vitals page, or to Activity Monitor for what has no window to show.
    var showUse: (AppUse) -> Void = { _ in }
    var copyClipboardItem: (UUID) -> Bool = { _ in false }
    var togglePinClipboardItem: (UUID) -> Void = { _ in }
    var removeClipboardItem: (UUID) -> Void = { _ in }
    var clearClipboard: () -> Void = {}
    var undoClipboard: () -> Void = {}
    var toggleClipboardStack: (UUID) -> Void = { _ in }
    var popClipboardStack: () -> Void = {}
    var setClipboardMode: (ClipboardViewMode) -> Void = { _ in }
    /// Goes to the clipboard's page, on what was copied or on the notes.
    var showClipboard: (ClipboardViewMode) -> Void = { _ in }
    var updateScratchpad: (String) -> Void = { _ in }
    var clearScratchpad: () -> Void = {}
    var undoScratchpad: () -> Void = {}
    var copyScratchpad: () -> Void = {}
    var startFocus: (FocusSession) -> Void = { _ in }
    var advanceFocus: (ActivityID) -> Void = { _ in }
    var toggleKeepAwake: () -> Void = {}
    var startKeepAwake: (TimeInterval?) -> Void = { _ in }
    var transformShelfItems: (FileTransformKind, [URL]) -> Void = { _, _ in }
    let line = QuickLine()
    /// The page of a transform came on screen, or left it.
    var viewFileWork: (ActivityID, Bool) -> Void = { _, _ in }
    /// Makes a finished video once more, in so many bytes.
    var resizeFile: (ActivityID, Int64) -> Void = { _, _ in }
}

enum MediaCommand: Equatable {
    case play, pause, togglePlayPause, next, previous, seek(TimeInterval)
}

private struct IslandActionsKey: EnvironmentKey {
    static let defaultValue: IslandActions? = nil
}

private struct WantedSizeKey: EnvironmentKey {
    static let defaultValue: Int64? = nil
}

private struct SelectedControlKey: EnvironmentKey {
    static let defaultValue: PageControl? = nil
}

private struct IslandGlowsKey: EnvironmentKey { static let defaultValue = true }

private struct ArtworkProviderKey: EnvironmentKey {
    static let defaultValue: ArtworkProvider? = nil
}

private struct AgendaKey: EnvironmentKey {
    static let defaultValue: [CalendarEventFacts] = []
}

private struct HomeToolsKey: EnvironmentKey {
    static let defaultValue = HomeTool.atFirst
}

private struct VitalsKey: EnvironmentKey {
    static let defaultValue: VitalsMonitor? = nil
}

private struct ShelfSelectionKey: EnvironmentKey {
    static let defaultValue = ShelfSelection()
}

private struct IslandKeepAwakeKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ShowsHUDPercentageKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var agenda: [CalendarEventFacts] {
        get { self[AgendaKey.self] }
        set { self[AgendaKey.self] = newValue }
    }

    /// The buttons in Home's row.
    var homeTools: [HomeTool] {
        get { self[HomeToolsKey.self] }
        set { self[HomeToolsKey.self] = newValue }
    }

    var vitals: VitalsMonitor? {
        get { self[VitalsKey.self] }
        set { self[VitalsKey.self] = newValue }
    }

    var shelfSelection: ShelfSelection {
        get { self[ShelfSelectionKey.self] }
        set { self[ShelfSelectionKey.self] = newValue }
    }

    var islandActions: IslandActions? {
        get { self[IslandActionsKey.self] }
        set { self[IslandActionsKey.self] = newValue }
    }

    /// Whether the island may take colour from what it shows (a setting).
    var islandGlows: Bool {
        get { self[IslandGlowsKey.self] }
        set { self[IslandGlowsKey.self] = newValue }
    }

    /// What the keyboard is on, on the open page.
    var selectedControl: PageControl? {
        get { self[SelectedControlKey.self] }
        set { self[SelectedControlKey.self] = newValue }
    }

    /// Where the keyboard or VoiceOver moved the size slider of the open page.
    var wantedSize: Int64? {
        get { self[WantedSizeKey.self] }
        set { self[WantedSizeKey.self] = newValue }
    }

    var artwork: ArtworkProvider? {
        get { self[ArtworkProviderKey.self] }
        set { self[ArtworkProviderKey.self] = newValue }
    }

    var islandKeepAwake: Bool {
        get { self[IslandKeepAwakeKey.self] }
        set { self[IslandKeepAwakeKey.self] = newValue }
    }

    /// Whether volume and brightness HUDs show a numeric percentage readout beside the bar.
    var showsHUDPercentage: Bool {
        get { self[ShowsHUDPercentageKey.self] }
        set { self[ShowsHUDPercentageKey.self] = newValue }
    }
}

/// Holds decoded artwork outside the model so activities stay small and comparable, and
/// decides which cover is on screen while a new track's artwork loads (`ArtworkHold`).
@MainActor @Observable
final class ArtworkProvider {
    /// Same workaround as `IslandViewState`. The macro's use of `_$observationRegistrar` is
    /// observed compiler behaviour, not a documented extension point.
    @ObservationIgnored private let _$observationRegistrar = StoreThenNotifyRegistrar()
    private(set) var images: [String: NSImage] = [:]
    private(set) var tints: [String: Color] = [:]
    /// The cover the island draws: the current track's, or the previous one while it loads.
    private(set) var face: ArtworkHold.Face = .placeholder
    @ObservationIgnored private var hold = ArtworkHold()
    @ObservationIgnored private var retention = ArtworkRetention()
    @ObservationIgnored private var expiry: DispatchWorkItem?
    /// Faces each cover on screen still shows or is turning to, so they are never evicted mid-turn.
    @ObservationIgnored private var pins: [UUID: Set<String>] = [:]

    func store(_ image: NSImage, for id: String) {
        images[id] = image
        tints[id] = Self.tint(of: image)
        evict(retention.stored(id, protecting: protected))
        update { $0.arrived(id) }
    }

    /// Keeps `faces` decoded for `owner` until it pins others or unpins.
    func pin(_ faces: Set<ArtworkHold.Face>, owner: UUID) {
        let ids = Set(faces.compactMap(\.artworkID))
        guard pins[owner] != ids else { return }
        pins[owner] = ids
        evict(retention.trim(protecting: protected))
    }

    func unpin(owner: UUID) {
        guard pins.removeValue(forKey: owner) != nil else { return }
        evict(retention.trim(protecting: protected))
    }

    /// Lets go of every cover but the ones on screen and the one that is wanted.
    func trim() { evict(retention.clear(protecting: protected)) }

    private var protected: Set<String> {
        var ids = pins.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        if let shown = face.artworkID { ids.insert(shown) }
        if let wanted = hold.wanted { ids.insert(wanted) }
        return ids
    }

    private func evict(_ ids: [String]) {
        for id in ids {
            images[id] = nil
            tints[id] = nil
        }
    }

    /// The current track's artwork. `holdPrevious` is false for a new player, which should not
    /// inherit the last session's cover.
    func want(_ id: String?, holdPrevious: Bool) {
        let available = id.map { images[$0] != nil } ?? false
        update { $0.want(id, available: available, now: Date(), holdPrevious: holdPrevious) }
    }

    /// The player reported nothing: stop holding the previous cover.
    func endHold() {
        update { $0.endHold() }
    }

    func image(_ id: String?) -> NSImage? { id.flatMap { images[$0] } }
    func tint(_ id: String?) -> Color? { id.flatMap { tints[$0] } }

    func tint(of face: ArtworkHold.Face) -> Color? {
        if case .artwork(let id) = face { tints[id] } else { nil }
    }

    private func update(_ change: (inout ArtworkHold) -> Void) {
        change(&hold)
        if face != hold.face { face = hold.face }
        expiry?.cancel()
        expiry = nil
        guard let deadline = hold.deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.update { $0.expire(now: Date()) } }
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: work)
    }

    /// How far apart a pixel's strongest and weakest channels are when it counts as coloured.
    /// Below this the hue is a cast or compression noise, and lifting it would invent a colour.
    private static let leastChroma = 0.08

    /// A vivid colour from the artwork for bars and progress: the most vivid pixel of the 8×8
    /// thumbnail, lifted in saturation and brightness so it reads on black. Neutral when no
    /// pixel has a colour of its own, as in a black-and-white cover.
    static func tint(of image: NSImage) -> Color {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return LiltStyle.defaultAccent }
        let size = 8
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return LiltStyle.defaultAccent }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
        var best: (score: Double, r: Double, g: Double, b: Double)?
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let maxC = max(r, g, b), minC = min(r, g, b)
            guard maxC - minC >= leastChroma else { continue }
            let score = (maxC - minC) / maxC * 0.7 + maxC * 0.3
            if score > best?.score ?? 0 { best = (score, r, g, b) }
        }
        guard let best else { return LiltStyle.neutralTint }
        let ns = NSColor(srgbRed: best.r, green: best.g, blue: best.b, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        ns.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(1, max(0.45, saturation)), brightness: max(0.82, brightness))
    }
}

/// `@State` is a macro in the macOS 27 SDK whose plugin ships only with Xcode. The wrapper
/// type is unchanged, so views use it through this alias and build with the Command Line Tools.
typealias LocalState = SwiftUI.State
