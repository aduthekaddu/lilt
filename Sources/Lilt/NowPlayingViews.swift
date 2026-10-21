import LiltCore
import SwiftUI

struct NowPlayingExpanded: View {
    let activity: Activity
    let content: NowPlayingContent
    @Environment(\.islandActions) private var actions
    @Environment(\.artwork) private var artwork

    /// The tint of the cover on screen, which can lag the track briefly while its artwork loads.
    private var tint: Color { artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 13) {
                SharedSlot(activity: activity, role: .artwork, stage: .expanded)
                VStack(alignment: .leading, spacing: 2) {
                    Text(content.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LiltStyle.primary)
                        .morphTitle(activity)
                    Text(content.artist.isEmpty ? content.album : content.artist)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                }
                .lineLimit(1)
                .id("\(content.title)|\(content.artist)")
                .transition(.opacity)
                Spacer(minLength: 8)
                SharedSlot(activity: activity, role: .bars, stage: .expanded)
            }
            .animation(.spring(response: 0.35, dampingFraction: 1), value: content.title)

            Scrubber(content: content, tint: tint) { position in actions?.media(.seek(position)) }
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

/// Position from the model's anchor and rate, ticking once a second only while playing and visible.
struct Scrubber: View {
    let content: NowPlayingContent
    let tint: Color
    let seek: (TimeInterval) -> Void
    @LocalState private var dragFraction: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: content.isPlaying ? 1 : 3600)) { context in
            let duration = content.duration ?? 0
            let position = content.position(at: context.date)
            let fraction = dragFraction ?? (duration > 0 ? position / duration : 0)
            HStack(spacing: 8) {
                Text(Self.format(dragFraction.map { $0 * duration } ?? position))
                    .frame(width: 36, alignment: .leading)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LiltStyle.track).frame(height: dragFraction == nil ? 4 : 6)
                        Capsule().fill(dragFraction == nil ? LiltStyle.primary.opacity(0.85) : tint)
                            .frame(width: max(4, proxy.size.width * fraction), height: dragFraction == nil ? 4 : 6)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { dragFraction = min(1, max(0, $0.location.x / proxy.size.width)) }
                        .onEnded { _ in
                            if let dragFraction, duration > 0 { seek(dragFraction * duration) }
                            dragFraction = nil
                        })
                    .animation(.spring(response: 0.25, dampingFraction: 0.85), value: dragFraction == nil)
                }
                Text(duration > 0 ? "-" + Self.format(max(0, duration - position)) : "")
                    .frame(width: 40, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(LiltStyle.tertiary)
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(min(max(0, seconds), 359_999).rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
