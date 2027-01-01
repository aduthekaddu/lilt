import LiltCore
import SwiftUI

/// The words of the song, below the buttons of the open Now Playing page.
struct LyricsPane: View {
    let content: NowPlayingContent
    let tint: Color
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion

    /// Told apart by what kind of thing is shown, so that a new song's words replace the old ones with a fade.
    private var key: String {
        switch content.lyrics {
        case .closed: "closed"
        case .asking: "asking"
        case .loading: "loading"
        case .showing(.synced): "synced \(content.title)"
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
                case .showing(.synced(let lyrics)): SyncedLines(content: content, lyrics: lyrics)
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

/// The lines, with the one that is sung now bright and in place. It wakes up once for each line, and never while
/// the song is paused.
private struct SyncedLines: View {
    let content: NowPlayingContent
    let lyrics: SyncedLyrics
    @Environment(\.renderMeter) private var meter

    var body: some View {
        TimelineView(.explicit([.distantPast] + lyrics.turns(of: content))) { context in
            let _ = meter?.clockTick()
            LyricLines(lyrics: lyrics, current: lyrics.index(of: content, at: max(context.date, Date())))
        }
    }
}

private struct LyricLines: View {
    let lyrics: SyncedLyrics
    let current: Int?
    /// The user reads ahead or back. The song does not pull the words away until a moment after.
    @LocalState private var isBrowsing = false
    @LocalState private var isScrolling = false
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    /// The line that is sung stands above the middle, so more of what comes shows than of what was.
    private static let place = UnitPoint(x: 0, y: 0.36)
    private var follow: Animation? { motion?.reduceMotion == true ? nil : .spring(response: 0.55, dampingFraction: 0.86) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: openSize.scale(9)) {
                    ForEach(lyrics.lines.indices, id: \.self) { index in
                        LyricLine(text: lyrics.lines[index].text, turn: current.map { index == $0 ? .now : index < $0 ? .past : .next } ?? .next) {
                            isBrowsing = false
                            actions?.media(.seek(lyrics.lines[index].time))
                        }
                        .id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Room for the first and the last line to stand in their place.
                .padding(.vertical, openSize.scale(44))
            }
            .modifier(ReportsScrolling { isScrolling = $0 })
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                         .init(color: .black, location: 0.72), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .onAppear { proxy.scrollTo(current ?? 0, anchor: Self.place) }
            .onChange(of: current) { _, new in
                if !isBrowsing { withAnimation(follow) { proxy.scrollTo(new ?? 0, anchor: Self.place) } }
            }
            .onChange(of: isScrolling) { _, scrolls in if scrolls { isBrowsing = true } }
            .task(id: isScrolling) {
                guard isBrowsing, !isScrolling else { return }
                do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
                isBrowsing = false
                withAnimation(follow) { proxy.scrollTo(current ?? 0, anchor: Self.place) }
            }
        }
    }
}

/// Tells when fingers move the view. Before macOS 15 nothing tells, and the words always follow the song.
private struct ReportsScrolling: ViewModifier {
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollPhaseChange { _, phase in changed(phase == .interacting || phase == .decelerating || phase == .tracking) }
        } else {
            content
        }
    }
}

/// One line. A click goes to where it is sung.
private struct LyricLine: View {
    enum Turn { case past, now, next }

    let text: String
    let turn: Turn
    let seek: () -> Void
    @LocalState private var isHovered = false
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    private var opacity: Double {
        switch turn {
        case .now: 1
        case .next: isHovered ? 0.72 : 0.42
        case .past: isHovered ? 0.6 : 0.26
        }
    }

    var body: some View {
        let reduce = motion?.reduceMotion == true
        Button(action: seek) {
            Group {
                if text.isEmpty {
                    Image(systemName: "music.note").font(.system(size: openSize.scale(12), weight: .bold))
                } else {
                    Text(text).font(.system(size: openSize.scale(16), weight: .bold)).multilineTextAlignment(.leading)
                }
            }
            .foregroundStyle(Color.white.opacity(opacity))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(turn == .now || reduce ? 1 : 0.95, anchor: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduce ? .easeOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.8), value: turn)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(Text(text.isEmpty ? "Music" : text))
        .accessibilityHint(Text("Plays from here"))
        .accessibilityAddTraits(turn == .now ? .isSelected : [])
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
