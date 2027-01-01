import AppKit
import LiltCore
import SwiftUI

struct NowPlayingExpanded: View {
    let activity: Activity
    let content: NowPlayingContent
    @Environment(\.islandActions) private var actions
    @Environment(\.artwork) private var artwork
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.renderMeter) private var meter
    @Environment(\.islandGlows) private var glows
    @Environment(\.colorSchemeContrast) private var contrast

    /// The fixed accent, or the tint of the cover on screen, which can lag the track briefly while its artwork loads.
    private var tint: Color { accent ?? artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent }

    /// The line under the title: the artist, or the album when there is none.
    private var byline: String { content.artist.isEmpty ? content.album : content.artist }

    /// Players that do not say who sings, as a browser's video, have no words to look up.
    private var canHaveLyrics: Bool { LyricsQuery(content) != nil }

    var body: some View {
        let _ = meter?.pageBody()
        return VStack(spacing: 0) {
            player.frame(height: openSize.scale(IslandLayout.playerHeight), alignment: .bottom)
            if content.lyrics.isOpen {
                LyricsPane(content: content)
                    .padding(.top, openSize.scale(10))
                    .frame(height: openSize.scale(IslandLayout.lyricsRowHeight))
                    .background { if glows, contrast != .increased, let light { light.modifier(FillsPageBottom()) } }
                    .transition(.islandFade(motion ?? MotionSystem()))
            }
        }
    }

    /// The cover's colours behind the words, once there are some.
    private var light: CoverLight? {
        guard case .showing(let result) = content.lyrics, let artwork, let id = artwork.face.artworkID else { return nil }
        switch result {
        case .synced, .plain: return CoverLight(cover: artwork.image(id), id: id, isPlaying: content.isPlaying)
        case .instrumental, .unknown, .failed: return nil
        }
    }

    private var player: some View {
        VStack(spacing: openSize.scale(10)) {
            HStack(spacing: openSize.scale(13)) {
                SharedSlot(activity: activity, role: .artwork, stage: .expanded)
                    .overlay {
                        if let bundleID = content.sourceBundleID {
                            Button { actions?.openApp(bundleID) } label: { Color.clear.contentShape(Rectangle()) }
                                .buttonStyle(.plain)
                                .help("Open player")
                                .accessibilityLabel(Text("Open player"))
                        }
                    }
                    .magneticSurface(maxTilt: 7, maxShift: 2, cornerRadius: openSize.scale(13), spotlightOpacity: 0.16)
                // A new track's words are replaced, as everywhere else, while its cover turns over.
                // A line that does not fit scrolls; where the words come from is unchanged.
                VStack(alignment: .leading, spacing: openSize.scale(2)) {
                    InPlaceSwap(key: content.title) {
                        GentleLine(text: content.title, font: .system(size: openSize.scale(15), weight: .semibold),
                                   uiFont: .systemFont(ofSize: openSize.scale(15), weight: .semibold), color: LiltStyle.primary)
                    }
                    .morphTitle(activity)
                    InPlaceSwap(key: byline) {
                        GentleLine(text: byline, font: .system(size: openSize.scale(12.5), weight: .medium),
                                   uiFont: .systemFont(ofSize: openSize.scale(12.5), weight: .medium), color: LiltStyle.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: openSize.scale(8))
                SharedSlot(activity: activity, role: .bars, stage: .expanded)
            }

            Scrubber(content: content, tint: tint, tintsProgress: accent != nil) { position in actions?.media(.seek(position)) }
                .frame(height: openSize.scale(16))

            HStack(spacing: openSize.scale(22)) {
                Button { actions?.media(.previous) } label: { Image(systemName: "backward.fill") }
                    .buttonStyle(IslandButtonStyle(size: 32))
                    .accessibilityLabel("Previous track")
                Button { actions?.media(.togglePlayPause) } label: {
                    Image(systemName: content.isPlaying ? "pause.fill" : "play.fill")
                        .modifier(SymbolChange())
                }
                .buttonStyle(IslandButtonStyle(size: 38, prominent: true))
                .accessibilityLabel(content.isPlaying ? "Pause" : "Play")
                Button { actions?.media(.next) } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(IslandButtonStyle(size: 32))
                    .accessibilityLabel("Next track")
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                Button { actions?.showOutputMenu() } label: { Image(systemName: "airplayaudio") }
                    .buttonStyle(IslandButtonStyle(size: 28))
                    .help("Output")
                    .accessibilityLabel(Text("Audio output"))
            }
            .overlay(alignment: .leading) {
                if canHaveLyrics || content.lyrics.isOpen {
                    Button { actions?.lyrics(.toggled) } label: {
                        Image(systemName: content.lyrics.isOpen ? "quote.bubble.fill" : "quote.bubble").modifier(SymbolChange())
                    }
                    .buttonStyle(IslandButtonStyle(size: 28, prominent: content.lyrics.isOpen))
                    .help(content.lyrics.isOpen ? "Hide lyrics" : "Show lyrics")
                    .accessibilityLabel(Text("Lyrics"))
                    .accessibilityAddTraits(content.lyrics.isOpen ? .isSelected : [])
                }
            }
        }
    }
}

/// One line of the open Now Playing page. When the words do not fit, they rest, ease to the end,
/// rest, and ease back (`LineScroll`), and repeat while this line is on screen. Reduce Motion
/// keeps the ellipsis. A line that fits, and the compact and peek titles, are unchanged.
/// While the line scrolls, only edges that currently clip text fade over a few points so the first
/// character stays sharp at rest. The full words stay available to VoiceOver at all times.
private struct GentleLine: View {
    let text: String
    let font: Font
    let uiFont: NSFont
    let color: Color
    @Environment(\.islandMotion) private var motion
    @Environment(\.renderMeter) private var meter
    @LocalState private var width: CGFloat = 0
    @LocalState private var shift: CGFloat = 0

    /// Soft edge while a line overflows. A line that fits is not masked.
    private static let edgeFade: CGFloat = 8

    private var reduce: Bool { motion?.reduceMotion == true }

    private var overflow: CGFloat {
        guard width > 1 else { return 0 }
        let natural = (text as NSString).size(withAttributes: [.font: uiFont]).width
        return max(0, natural - width)
    }

    private var scrolls: Bool { !reduce && LineScroll(overflow: Double(overflow)).moves }

    var body: some View {
        let _ = meter?.lineBody()
        let leadingFade: CGFloat = scrolls && shift > 0.5 ? Self.edgeFade : 0
        let trailingFade: CGFloat = scrolls && (overflow - shift) > 0.5 ? Self.edgeFade : 0
        // The moving copy is hidden from VoiceOver. Opacity zero would drop the words from the
        // accessibility tree, so the label lives on this container and is always the full line.
        return ZStack(alignment: .leading) {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(scrolls ? 0 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
                    if scrolls {
                        Text(text)
                            .font(font)
                            .foregroundStyle(color)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .offset(x: -shift)
                    }
                }
                .clipped()
                .modifier(ScrollEdgeFade(leading: leadingFade, trailing: trailingFade, width: width))
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { width = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, new in width = new }
                            .onChange(of: text) { _, _ in width = proxy.size.width }
                    }
                }
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(false)
        .accessibilityLabel(Text(text))
        .accessibilityAddTraits(.isStaticText)
        .task(id: ScrollIdentity(text: text, width: Int(width.rounded()), reduce: reduce)) {
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) { shift = 0 }
                let extra = overflow
                let scroll = LineScroll(overflow: Double(extra))
                guard scroll.moves, !reduce else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(LineScroll.rest)) } catch { return }
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: scroll.travel)) { shift = extra }
                    do { try await Task.sleep(for: .seconds(scroll.travel + LineScroll.rest)) } catch { return }
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: scroll.travel)) { shift = 0 }
                    do { try await Task.sleep(for: .seconds(scroll.travel)) } catch { return }
                }
            }
    }
}

private struct ScrollIdentity: Hashable {
    var text: String
    var width: Int
    var reduce: Bool
}

/// Fades whichever edges of a scrolling line currently clip text. At rest (`leading == 0`), the
/// first character remains crisp and unmasked.
private struct ScrollEdgeFade: ViewModifier {
    var leading: CGFloat
    var trailing: CGFloat
    var width: CGFloat

    func body(content: Content) -> some View {
        if (leading > 0 || trailing > 0), width > 1 {
            let leadFrac = min(0.45, max(0, leading / width))
            let trailFrac = min(0.45, max(0, trailing / width))
            let stops: [Gradient.Stop] = [
                .init(color: .black.opacity(leadFrac > 0 ? 0 : 1), location: 0),
                .init(color: .black, location: leadFrac),
                .init(color: .black, location: 1 - trailFrac),
                .init(color: .black.opacity(trailFrac > 0 ? 0 : 1), location: 1),
            ]
            content.mask(LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing))
        } else {
            content
        }
    }
}

/// Position from the model's anchor and rate. While playing and visible it ticks once a second.
/// Paused, it draws `position(at:)` for the moment it is shown and schedules nothing, so a paused
/// player does not keep a clock. A seek changes `content` and the view draws the new position.
/// The labels and the bar are the timeline's own content. The timeline does not write the date
/// back into this view. That write rebuilt the scrubber, and the rebuild passed a new `.now` into
/// the schedule, so the clock ran many times a second and the hosting view repainted with it.
/// The drag is a sibling of the clock. Play and pause swap the clock and leave the drag mounted,
/// so a pause clears the preview and the release still seeks.
struct Scrubber: View {
    let content: NowPlayingContent
    let tint: Color
    /// With a fixed accent the fill always takes the tint; matching the artwork, only while dragging.
    var tintsProgress = false
    let seek: (TimeInterval) -> Void
    /// The finger's place, and whether the drag is still open. See `ScrubberDrag`.
    @LocalState private var drag = ScrubberDrag()
    /// Normalized cursor position along the bar while hovering, nil at rest (zero work when unhovered).
    @LocalState private var hoverFraction: Double? = nil
    @Environment(\.renderMeter) private var meter
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    /// The time labels' frames. The hit target uses the same widths, so it sits on the bar.
    private var elapsedWidth: CGFloat { openSize.scale(36) }
    private var remainingWidth: CGFloat { openSize.scale(40) }
    private var rowSpacing: CGFloat { openSize.scale(8) }
    private func barHeight(dragging: Bool, hovering: Bool) -> CGFloat {
        openSize.scale(dragging ? 7 : (hovering ? 5 : 4))
    }

    var body: some View {
        let _ = meter?.scrubberBody()
        // The hit target is a sibling of the clock, so play and pause can swap the clock
        // without taking the gesture with them.
        return ZStack {
            clock.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
            hitTarget.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { SpokenPosition(content: content, seek: seek) }
        // A drag cut short by the duration going away must not come back with it.
        .onChange(of: content.duration) { _, duration in
            if (duration ?? 0) <= 0 {
                drag.ended()
                hoverFraction = nil
            }
        }
        .onChange(of: content.isPlaying) { _, _ in
            // The preview lives here and the gesture used to live in a clock view that play
            // and pause replaced, so the drag could end with no `onEnded` and the preview
            // stayed. The hit target stays one view. Clearing the preview still covers a cancel.
            // The drag stays open, so a release that does arrive seeks from where the finger is.
            drag.playStateChanged()
        }
    }

    /// The moving clock, or one paint of the paused position. The paused branch schedules nothing.
    @ViewBuilder private var clock: some View {
        if content.showsMovingPlayhead {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let _ = meter?.clockTick()
                track(at: context.date)
            }
        } else {
            track(at: Date())
        }
    }

    /// Covers the bar and nothing else. It is not inside the clock, so play and pause do not remove it.
    private var hitTarget: some View {
        let duration = content.duration ?? 0
        let canSeek = duration > 0
        return HStack(spacing: rowSpacing) {
            Color.clear.frame(width: elapsedWidth).allowsHitTesting(false)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard canSeek, proxy.size.width > 0 else {
                                if hoverFraction != nil { hoverFraction = nil }
                                return
                            }
                            switch phase {
                            case .active(let point):
                                hoverFraction = min(1, max(0, Double(point.x / proxy.size.width)))
                            case .ended:
                                hoverFraction = nil
                            }
                        }
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let width = proxy.size.width
                                guard width > 0 else { return }
                                drag.moved(to: value.location.x / width)
                            }
                            .onEnded { value in
                                // Read the duration now. The one captured when the drag began may
                                // have since gone away, and that release must not seek.
                                let position = drag.release(at: value.location.x, width: proxy.size.width, duration: content.duration ?? 0)
                                drag.ended()
                                if let position { seek(position) }
                            }, including: canSeek ? .all : .none)
                    if canSeek, let previewFraction = drag.fraction ?? hoverFraction, proxy.size.width > 0 {
                        let clampedX = min(max(openSize.scale(18), proxy.size.width * previewFraction),
                                           max(openSize.scale(18), proxy.size.width - openSize.scale(18)))
                        Text(Self.format(previewFraction * duration))
                            .font(.system(size: openSize.scale(9), weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(LiltStyle.primary)
                            .padding(.horizontal, openSize.scale(5))
                            .padding(.vertical, openSize.scale(1.5))
                            .background(Capsule().fill(Color.black.opacity(0.86)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                            .position(x: clampedX, y: -openSize.scale(10))
                            .allowsHitTesting(false)
                    }
                }
            }
            Color.clear.frame(width: remainingWidth).allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }

    private func track(at date: Date) -> some View {
        meter?.facePaint()
        let duration = content.duration ?? 0
        // Without a duration there is nothing to seek within: no scrubbing, no time left.
        let canSeek = duration > 0
        let dragging = canSeek ? drag.fraction : nil
        let hovering = canSeek && hoverFraction != nil
        let position = content.position(at: date)
        let fraction = dragging ?? (canSeek ? position / duration : 0)
        // While dragging, both labels and the bar preview the seek position.
        let shown = dragging.map { $0 * duration } ?? position
        let reduce = motion?.reduceMotion == true
        let activeHeight = barHeight(dragging: dragging != nil, hovering: hovering)
        return HStack(spacing: rowSpacing) {
            Text(Self.format(shown))
                .contentTransition(reduce ? .identity : .numericText())
                .frame(width: elapsedWidth, alignment: .leading)
            GeometryReader { proxy in
                let micro = (motion ?? MotionSystem()).spring(.micro)
                ZStack(alignment: .leading) {
                    Capsule().fill(LiltStyle.track).frame(height: activeHeight)
                    if let hoverFraction, dragging == nil, canSeek {
                        Capsule().fill(Color.white.opacity(0.06))
                            .frame(width: max(activeHeight, proxy.size.width * hoverFraction), height: activeHeight)
                    }
                    Capsule().fill(dragging == nil && !tintsProgress ? LiltStyle.primary.opacity(0.88) : tint)
                        .frame(width: max(barHeight(dragging: false, hovering: false), proxy.size.width * fraction), height: activeHeight)
                }
                .frame(maxHeight: .infinity)
                .jumpsWithReduceMotion()
                .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: dragging == nil)
                .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: hovering)
            }
            Text(canSeek ? "-" + Self.format(max(0, duration - shown)) : "")
                .contentTransition(reduce ? .identity : .numericText())
                .frame(width: remainingWidth, alignment: .trailing)
        }
        .font(.system(size: openSize.scale(10), weight: .medium, design: .rounded).monospacedDigit())
        .foregroundStyle(LiltStyle.tertiary)
        .allowsHitTesting(false)
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(min(max(0, seconds), 359_999).rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The position as VoiceOver finds it: a slider that says where the track is and moves it a step at a
/// time, or only the words when the source cannot seek.
///
/// An AppKit view, because it works out the position when asked. It adds nothing to the scrubber's
/// clock, has no news for VoiceOver every second, and play and pause leave it in place, and VoiceOver
/// with it. A SwiftUI element would sit inside the clock and be a new one after each of those.
private struct SpokenPosition: NSViewRepresentable {
    let content: NowPlayingContent
    let seek: (TimeInterval) -> Void

    func makeNSView(context: Context) -> Element { Element() }

    func updateNSView(_ element: Element, context: Context) {
        element.seek = seek
        element.reported = content
    }

    final class Element: NSView {
        var seek: (TimeInterval) -> Void = { _ in }
        var reported: NowPlayingContent? {
            didSet { if reported != oldValue { step = nil } }
        }
        /// The latest step, as the player should report it soon. It counts for a second: VoiceOver reads
        /// the new position at once, and a quick second step goes on from there.
        private var step: (content: NowPlayingContent, taken: ContinuousClock.Instant)?

        private var content: NowPlayingContent? {
            if let step, step.taken.duration(to: .now) < .seconds(1) { step.content } else { reported }
        }

        private var duration: TimeInterval? { reported?.duration.flatMap { $0 > 0 ? $0 : nil } }

        private var words: String? {
            content?.spokenPosition(at: Date())
        }

        /// Moves by a twentieth of the track, so twenty steps cross any length, but by a second at least:
        /// the position is read in whole seconds.
        private func move(by steps: Double) -> Bool {
            let now = Date()
            guard let duration, var moved = content else { return false }
            moved.elapsed = min(duration, max(0, moved.position(at: now) + steps * max(1, duration / 20)))
            moved.elapsedAnchor = now
            seek(moved.elapsed)
            step = (moved, .now)
            NSAccessibility.post(element: self, notification: .valueChanged)
            return true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { duration == nil ? .staticText : .slider }
        override func accessibilityLabel() -> String? { "Position" }
        override func accessibilityValue() -> Any? {
            duration == nil ? words : content?.position(at: Date())
        }
        override func accessibilityValueDescription() -> String? { words }
        override func accessibilityMinValue() -> Any? { duration == nil ? nil : 0 }
        override func accessibilityMaxValue() -> Any? { duration }
        override func accessibilityPerformIncrement() -> Bool { move(by: 1) }
        override func accessibilityPerformDecrement() -> Bool { move(by: -1) }

        override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
            switch selector {
            case #selector(accessibilityPerformIncrement), #selector(accessibilityPerformDecrement): duration != nil
            default: super.isAccessibilitySelectorAllowed(selector)
            }
        }
    }
}

/// The scrubber's drag. Play and pause clear the preview and leave `open`, so a release that
/// arrives after the gesture was cancelled still seeks. The duration going away, and the finger
/// going up, clear both, and that release does not seek.
struct ScrubberDrag: Equatable {
    /// The finger's place in the bar, from 0 to 1. Nil when the bar shows the playhead.
    var fraction: Double?
    /// A drag is in progress. Survives play and pause.
    var open = false

    mutating func moved(to raw: Double) {
        open = true
        fraction = min(1, max(0, raw))
    }

    /// Play or pause. The thick preview comes down. The drag stays open.
    mutating func playStateChanged() {
        fraction = nil
    }

    /// The finger went up, or the duration went away.
    mutating func ended() {
        fraction = nil
        open = false
    }

    /// Where a release seeks, in seconds. Nil when this drag should not seek.
    func release(at x: Double, width: Double, duration: Double) -> Double? {
        guard open, duration > 0, width > 0 else { return nil }
        return min(1, max(0, x / width)) * duration
    }
}
