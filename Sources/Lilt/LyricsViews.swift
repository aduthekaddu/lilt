import LiltCore
import SwiftUI

/// The words of the song, below the buttons of the open Now Playing page.
struct LyricsPane: View {
    let content: NowPlayingContent
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion

    /// Told apart by what kind of thing is shown, so that a new song's words replace the old ones with a fade.
    private var key: String {
        switch content.lyrics {
        case .closed: "closed"
        case .asking: "asking"
        case .loading: "loading"
        case .showing(.synced(let lyrics)): "synced \(content.title) \(content.artist) \(lyrics.lines.count)"
        case .showing(.plain): "plain \(content.title)"
        case .showing(.instrumental): "instrumental"
        case .showing(.unknown): "unknown"
        case .showing(.failed): "failed"
        }
    }

    var body: some View {
        ZStack {
            Group {
                switch content.lyrics {
                case .closed: EmptyView()
                case .asking:
                    LyricsNote(symbol: "quote.bubble", title: "Look up the words of your songs?",
                               detail: "Lilt asks \(actions?.lyricsServer ?? "a server") and sends the song's title, artist, album and length. Nothing else leaves your Mac.",
                               button: ("Look Up Lyrics", { actions?.lyrics(.allowed(true)) }))
                case .loading: LyricsWait()
                case .showing(.synced(let lyrics)): SungLines(content: content, lyrics: lyrics)
                case .showing(.plain(let words)): PlainWords(words: words)
                case .showing(.instrumental): LyricsNote(symbol: "pianokeys", title: "Just music", detail: "This one has no words.")
                case .showing(.unknown): LyricsNote(symbol: "text.badge.xmark", title: "No lyrics for this one", detail: "Nobody has written them down yet.")
                case .showing(.failed):
                    LyricsNote(symbol: "wifi.exclamationmark", title: "The lyrics did not arrive", detail: "Check your connection.",
                               button: ("Try Again", { actions?.lyrics(.retry) }))
                }
            }
            .id(key)
            .transition(.islandFade(motion ?? MotionSystem()))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.25), value: key)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Lyrics"))
    }
}

/// Words that came without times.
private struct PlainWords: View {
    let words: String
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Text(words)
                .font(.system(size: openSize.scale(13), weight: .medium))
                .lineSpacing(openSize.scale(5))
                .foregroundStyle(Color.white.opacity(0.78))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, openSize.scale(12))
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }
}

/// Something to say instead of words, and at most one thing to do about it.
private struct LyricsNote: View {
    let symbol: String
    let title: String
    let detail: String
    var button: (title: String, action: () -> Void)?
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(spacing: openSize.scale(5)) {
            Image(systemName: symbol)
                .font(.system(size: openSize.scale(17), weight: .medium))
                .foregroundStyle(LiltStyle.tertiary)
                .frame(height: openSize.scale(20))
            Text(title).font(.system(size: openSize.scale(13), weight: .semibold)).foregroundStyle(LiltStyle.primary)
            Text(detail)
                .font(.system(size: openSize.scale(11), weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(button.title, action: button.action).buttonStyle(PillButtonStyle()).padding(.top, openSize.scale(4))
            }
        }
        .frame(maxWidth: openSize.scale(330))
        .accessibilityElement(children: .contain)
    }
}

/// Stands in for the words. It does not move: they are there within a second or two, or not at all.
private struct LyricsWait: View {
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(alignment: .leading, spacing: openSize.scale(12)) {
            ForEach([0.62, 0.84, 0.48], id: \.self) { share in
                GeometryReader { room in
                    Capsule().fill(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.05)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: room.size.width * share)
                }
                .frame(height: openSize.scale(12))
            }
        }
        // Where the first lines will stand.
        .padding(.top, openSize.scale(24))
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Looking up the lyrics"))
    }
}

/// Reaches from under the player's buttons to the edges of the island, which cuts it to its shape.
struct FillsPageBottom: ViewModifier {
    @Environment(\.islandOpenSize) private var openSize

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, -openSize.scale(IslandLayout.pageInset))
            // The island swings a little past its height as it opens.
            .padding(.bottom, -openSize.scale(IslandLayout.pageBottom) - 24)
            .padding(.top, -openSize.scale(34))
            .allowsHitTesting(false)
            .transition(.opacity.animation(.easeInOut(duration: 0.7)))
    }
}
