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

    /// The fixed accent, or the tint of the cover on screen, which can lag the track briefly while its artwork loads.
    private var tint: Color { accent ?? artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent }

    /// The line under the title: the artist, or the album when there is none.
    private var byline: String { content.artist.isEmpty ? content.album : content.artist }

    var body: some View {
        VStack(spacing: OpenSpacing(openSize).gap(10)) {
            HStack(spacing: 13) {
                SharedSlot(activity: activity, role: .artwork, stage: .expanded)
                // A new track's words are replaced, as everywhere else, while its cover turns over.
                // A line that does not fit scrolls; where the words come from is unchanged.
                VStack(alignment: .leading, spacing: 2) {
                    InPlaceSwap(key: content.title) {
                        GentleLine(text: content.title, font: .system(size: 15, weight: .semibold),
                                   uiFont: .systemFont(ofSize: 15, weight: .semibold), color: LiltStyle.primary)
                    }
                    .morphTitle(activity)
                    InPlaceSwap(key: byline) {
                        GentleLine(text: byline, font: .system(size: 12.5, weight: .medium),
                                   uiFont: .systemFont(ofSize: 12.5, weight: .medium), color: LiltStyle.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 8)
                SharedSlot(activity: activity, role: .bars, stage: .expanded)
            }

            Scrubber(content: content, tint: tint, tintsProgress: accent != nil) { position in actions?.media(.seek(position)) }
                .frame(height: 16)

            HStack(spacing: 22) {
                Button { actions?.media(.previous) } label: { Image(systemName: "backward.fill") }
                    .buttonStyle(IslandButtonStyle(size: 32))
                Button { actions?.media(.togglePlayPause) } label: {
                    Image(systemName: content.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(IslandButtonStyle(size: 38, prominent: true))
                Button { actions?.media(.next) } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(IslandButtonStyle(size: 32))
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                Button { actions?.showOutputMenu() } label: { Image(systemName: "airplayaudio") }
                    .buttonStyle(IslandButtonStyle(size: 28))
                    .help("Output")
                    .accessibilityLabel(Text("Audio output"))
            }
        }
    }
}

/// One line of the open Now Playing page. When the words do not fit, they rest, ease to the end,
/// rest, and ease back (`LineScroll`), and repeat while this line is on screen. Reduce Motion
/// keeps the ellipsis. A line that fits, and the compact and peek titles, are unchanged.
/// While the line scrolls, both edges fade over a few points so a letter is not cut in half.
/// The full words stay available to VoiceOver whether or not the line is moving.
private struct GentleLine: View {
    let text: String
    let font: Font
    let uiFont: NSFont
    let color: Color
    @Environment(\.islandMotion) private var motion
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
        // The moving copy is hidden from VoiceOver. Opacity zero would drop the words from the
        // accessibility tree, so the label lives on this container and is always the full line.
        ZStack(alignment: .leading) {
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
                .modifier(ScrollEdgeFade(amount: scrolls ? Self.edgeFade : 0, width: width))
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

/// Fades a scrolling line at both ends of its frame. `amount` of zero leaves the line alone,
/// which is a line that fits or Reduce Motion's ellipsis.
private struct ScrollEdgeFade: ViewModifier {
    var amount: CGFloat
    var width: CGFloat

    func body(content: Content) -> some View {
        if amount > 0, width > 1 {
            let reach = min(amount, width / 2)
            let fraction = reach / width
            content.mask(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0), location: 0),
                        .init(color: .black, location: fraction),
                        .init(color: .black, location: 1 - fraction),
                        .init(color: .black.opacity(0), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        } else {
            content
        }
    }
}

/// Position from the model's anchor and rate. While playing and visible it ticks once a second.
/// Paused, it draws `position(at:)` for the moment it is shown and schedules nothing, so a paused
/// player does not keep a clock. A seek changes `content` and the view draws the new position.
/// The bar and its drag stay one view across play and pause. The clock is mounted beside it,
/// only while playing, so a play or pause does not replace the gesture and leave the preview up.
struct Scrubber: View {
    let content: NowPlayingContent
    let tint: Color
    /// With a fixed accent the fill always takes the tint; matching the artwork, only while dragging.
    var tintsProgress = false
    let seek: (TimeInterval) -> Void
    /// The finger's place in the bar. Cleared when the drag ends, when play or pause cancels
    /// it without an end, and when the duration goes away.
    @LocalState private var dragFraction: Double?
    /// A drag is in progress. Play and pause clear the preview and leave this, so the release
    /// still seeks. The duration disappearing clears both.
    @LocalState private var dragOpen = false
    /// The playhead's clock. The timeline writes it only while playing.
    @LocalState private var tick = Date()

    var body: some View {
        track(at: content.showsMovingPlayhead ? tick : Date())
            .background {
                if content.showsMovingPlayhead {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Color.clear
                            .onAppear { tick = context.date }
                            .onChange(of: context.date) { _, date in tick = date }
                    }
                }
            }
            // A drag cut short by the duration going away must not come back with it.
            .onChange(of: content.duration) { _, duration in
                if (duration ?? 0) <= 0 {
                    dragFraction = nil
                    dragOpen = false
                }
            }
            .onChange(of: content.isPlaying) { _, playing in
                // The preview lives here and the gesture used to live in a clock view that play
                // and pause replaced, so the drag could end with no `onEnded` and the preview
                // stayed. The bar stays one view. Clearing the preview still covers a cancel.
                // `dragOpen` stays, so a release that does arrive seeks from where the finger is.
                dragFraction = nil
                if playing { tick = Date() }
            }
    }

    private func track(at date: Date) -> some View {
        let duration = content.duration ?? 0
        // Without a duration there is nothing to seek within: no scrubbing, no time left.
        let canSeek = duration > 0
        let dragging = canSeek ? dragFraction : nil
        let position = content.position(at: date)
        let fraction = dragging ?? (canSeek ? position / duration : 0)
        // While dragging, both labels and the bar preview the seek position.
        let shown = dragging.map { $0 * duration } ?? position
        return HStack(spacing: 8) {
            Text(Self.format(shown))
                .frame(width: 36, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(LiltStyle.track).frame(height: dragging == nil ? 4 : 6)
                    Capsule().fill(dragging == nil && !tintsProgress ? LiltStyle.primary.opacity(0.85) : tint)
                        .frame(width: max(4, proxy.size.width * fraction), height: dragging == nil ? 4 : 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged {
                        dragOpen = true
                        dragFraction = min(1, max(0, $0.location.x / proxy.size.width))
                    }
                    .onEnded { value in
                        let open = dragOpen
                        dragOpen = false
                        dragFraction = nil
                        let width = proxy.size.width
                        guard open, duration > 0, width > 0 else { return }
                        seek(min(1, max(0, value.location.x / width)) * duration)
                    }, including: canSeek ? .all : .none)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: dragging == nil)
            }
            Text(canSeek ? "-" + Self.format(max(0, duration - shown)) : "")
                .frame(width: 40, alignment: .trailing)
        }
        .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
        .foregroundStyle(LiltStyle.tertiary)
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(min(max(0, seconds), 359_999).rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
