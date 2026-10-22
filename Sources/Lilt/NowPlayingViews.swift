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
                VStack(alignment: .leading, spacing: 2) {
                    InPlaceSwap(key: content.title) {
                        Text(content.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(LiltStyle.primary)
                    }
                    .morphTitle(activity)
                    InPlaceSwap(key: byline) {
                        Text(byline)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LiltStyle.secondary)
                    }
                }
                .lineLimit(1)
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

/// Position from the model's anchor and rate. While playing and visible it ticks once a second.
/// Paused, it draws `position(at:)` for the moment it is shown and schedules nothing, so a paused
/// player does not keep a clock. A seek changes `content` and the view draws the new position.
struct Scrubber: View {
    let content: NowPlayingContent
    let tint: Color
    /// With a fixed accent the fill always takes the tint; matching the artwork, only while dragging.
    var tintsProgress = false
    let seek: (TimeInterval) -> Void
    @LocalState private var dragFraction: Double?

    var body: some View {
        Group {
            if content.showsMovingPlayhead {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    track(at: context.date)
                }
            } else {
                track(at: .now)
            }
        }
        // A drag cut short by the duration going away must not come back with it.
        .onChange(of: content.duration) { _, duration in
            if (duration ?? 0) <= 0 { dragFraction = nil }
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
                    .onChanged { dragFraction = min(1, max(0, $0.location.x / proxy.size.width)) }
                    .onEnded { _ in
                        if let dragFraction, duration > 0 { seek(dragFraction * duration) }
                        dragFraction = nil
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
