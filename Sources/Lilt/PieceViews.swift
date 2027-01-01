import LiltCore
import SwiftUI

/// What a piece's view reads (`PieceController`).
@MainActor @Observable
final class PieceState {
    /// As `IslandViewState`: a cover that turns over flushes updates while the song is being stored.
    @ObservationIgnored private let _$observationRegistrar = StoreThenNotifyRegistrar()
    var activity: Activity
    /// The form on screen, which a pointer or news can make larger than the one the piece keeps.
    var form = PieceForm.drop
    /// The form that the size button gives it.
    var next = PieceForm.card
    /// From the middle of the drop's place to the middle of the piece, with y going down.
    var offset = CGSize.zero
    /// The size of the drop while it comes out of the notch and goes in again.
    var scale = 1.0
    var isShown = true
    /// No neck holds it. While one does, the piece is a part of the notch and has no edge of its own.
    var isLoose = true
    var isUnderPointer = false
    var showsProgress = true

    init(activity: Activity) { self.activity = activity }

    var shape: PieceShape { activity.pieceShape(form) }
}

/// What a piece's buttons do besides what `IslandActions` does.
@MainActor
struct PieceCommands {
    var resize: () -> Void = {}
    var goHome: () -> Void = {}
    /// Opens the piece to read what an agent asks.
    var read: () -> Void = {}
    /// Another request came into view, so a press meant for the one before must not answer it.
    var answersChanged: () -> Void = {}
}

/// A piece in the middle of its window.
struct PieceView: View {
    let piece: PieceState
    let island: IslandViewState
    let actions: IslandActions
    let artwork: ArtworkProvider
    let commands: PieceCommands

    var body: some View {
        let shape = piece.shape, outline = PieceOutline(radius: shape.radius)
        let isLoose = piece.isLoose
        PieceContent(piece: piece, commands: commands, actions: actions)
            .frame(width: shape.width, height: shape.height)
            .background { PieceBackdrop(outline: outline, usesGlass: island.usesGlass && isLoose) }
            .clipShape(outline)
            .overlay {
                outline.strokeBorder(Color.white.opacity(!isLoose ? 0 : island.highContrast ? 0.5 : 0.13), lineWidth: island.highContrast ? 1 : 0.75)
                    .allowsHitTesting(false)
            }
            .background {
                // The shadow of the outline alone, so that no word or cover inside draws one of its own.
                outline.fill(Color.black).shadow(color: .black.opacity(isLoose ? 0.34 : 0), radius: 13, y: 5).padding(1)
            }
            .scaleEffect(piece.scale)
            .opacity(piece.isShown ? 1 : 0)
            .offset(piece.offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("\(PageLabel(page: .activity(piece.activity.id), activity: piece.activity).title), floating"))
            .accessibilityAction(named: Text("Put back in the notch")) { commands.goHome() }
            .accessibilityAction(named: Text("Change size")) { commands.resize() }
            .environment(\.islandActions, actions)
            .environment(\.artwork, artwork)
            .environment(\.islandMotion, island.motion)
            .environment(\.visualizerMode, island.visualizerMode)
            .environment(\.soundListener, island.soundListener)
            .environment(\.islandAccent, island.accent.map { LiltStyle.accent($0) })
            .environment(\.colorScheme, .dark)
    }
}

/// A piece's outline: a circle, or a rectangle with the Mac's soft corners.
struct PieceOutline: InsettableShape {
    var radius: Double
    private var inset = 0.0

    init(radius: Double) { self.radius = radius }

    var animatableData: Double {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset), half = min(rect.width, rect.height) / 2
        let radius = min(max(0, radius - inset), half)
        return Path(roundedRect: rect, cornerRadius: radius, style: radius > half - 2 ? .circular : .continuous)
    }

    func inset(by amount: CGFloat) -> PieceOutline {
        var shape = self
        shape.inset += amount
        return shape
    }
}

private struct PieceBackdrop: View {
    let outline: PieceOutline
    let usesGlass: Bool

    var body: some View {
        if usesGlass, #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: outline).overlay { outline.fill(Color.black.opacity(0.42)) }
        } else {
            outline.fill(Color.black)
        }
    }
}

private struct PieceContent: View {
    let piece: PieceState
    let commands: PieceCommands
    let actions: IslandActions

    var body: some View {
        switch piece.activity.content {
        case .nowPlaying(let song): MusicPiece(piece: piece, song: song, commands: commands)
        case .timer(let timer): TimerPiece(piece: piece, timer: timer, commands: commands)
        case .agents(let board): AgentPiece(piece: piece, board: board, commands: commands, actions: actions)
        case .generic(let generic): GenericPiece(piece: piece, generic: generic, commands: commands)
        case .battery, .shelf, .clipboard, .vitals, .mixer, .files: EmptyView()
        }
    }
}

// MARK: - Shared parts

/// Another size, and back into the notch. They are there while the pointer is.
private struct PieceButtons: View {
    let piece: PieceState
    let commands: PieceCommands
    /// Over a cover they bring their own ground.
    var onPicture = false

    var body: some View {
        let shrinks = piece.next < piece.form
        HStack(spacing: 5) {
            button(shrinks ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                   shrinks ? "Make it small" : piece.next == .card ? "Keep it open" : "Make it large", commands.resize)
            button("arrow.up.to.line", "Put it back in the notch", commands.goHome)
        }
        .opacity(piece.isUnderPointer ? 1 : 0)
        .allowsHitTesting(piece.isUnderPointer)
        .animation(.easeOut(duration: 0.14), value: piece.isUnderPointer)
    }

    private func button(_ symbol: String, _ words: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IslandButtonStyle(size: 21))
            .background { if onPicture { Circle().fill(Color.black.opacity(0.5)) } }
            .help(words)
            .accessibilityLabel(Text(words))
    }
}

/// How far a song or a timer has come, drawn when it has moved by a pixel (`ProgressLine.nextDrawing`) and not before.
private struct PieceProgress<Edge: Shape>: View {
    let line: ProgressLine?
    let edge: Edge
    let length: Double
    let tint: Color
    let width: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.islandMotion) private var motion

    var body: some View {
        if let line {
            let style = StrokeStyle(lineWidth: width, lineCap: .round)
            ZStack {
                edge.stroke(Color.white.opacity(0.15), style: style)
                TimelineView(ProgressDrawings(line: line, width: length, pixel: 1 / displayScale)) { context in
                    edge.trim(from: 0, to: max(0.001, line.share(at: context.date))).stroke(tint, style: style)
                }
            }
            .animation((motion ?? MotionSystem()).progressSpring.map { .spring(response: $0.response, dampingFraction: $0.dampingRatio) }, value: line)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// A circle that starts at its top.
private struct Dial: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2,
                         startAngle: .degrees(-90), endAngle: .degrees(270), clockwise: false) }
    }
}

/// The lower rim of a card, round both corners, as the line under the closed island.
private struct CardRim: Shape {
    let radius: Double

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX + radius, y: rect.maxY), radius: radius)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY - radius), radius: radius)
        }
    }

    /// Along the edge, for how often to draw.
    static func length(_ shape: PieceShape) -> Double { shape.width + 0.6 * shape.radius }
}

private extension View {
    /// In the corner of a card, above its own buttons.
    func cardButtons(_ piece: PieceState, _ commands: PieceCommands) -> some View {
        frame(maxHeight: .infinity).overlay(alignment: .topTrailing) {
            PieceButtons(piece: piece, commands: commands).scaleEffect(0.8, anchor: .topTrailing).padding(.top, 6).padding(.trailing, 14)
        }
    }

    /// Laid out for one form at its size, and gone when the piece takes another.
    func ofForm(_ form: PieceForm, _ activity: Activity, _ motion: MotionSystem?) -> some View {
        let shape = activity.pieceShape(form)
        return frame(width: shape.width, height: shape.height).transition(.islandFade(motion ?? MotionSystem()))
    }
}

// MARK: - Music

private struct MusicPiece: View {
    let piece: PieceState
    let song: NowPlayingContent
    let commands: PieceCommands
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.islandMotion) private var motion
    @Environment(\.artwork) private var artwork
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandActions) private var actions

    private var tint: Color { accent ?? artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent }
    private var byline: String { song.artist.isEmpty ? song.album : song.artist }
    private var line: ProgressLine? { piece.showsProgress ? piece.activity.content.progressLine : nil }

    var body: some View {
        // One cover for every form, so it grows and travels with the piece.
        let cover: (side: Double, radius: Double, x: Double) = switch piece.form {
        case .drop: (line == nil ? 52 : 46, 26, 0)
        case .card: (60, 15, 12 + 30 - PieceShape.card.width / 2)
        case .full: (piece.shape.width, 32, 0)
        }
        ZStack {
            CoverArt(radius: cover.radius)
                .frame(width: cover.side, height: cover.side)
                .offset(x: cover.x)
                .accessibilityHidden(true)
            switch piece.form {
            case .drop:
                PieceProgress(line: line, edge: Dial(), length: 170, tint: tint, width: 2.5).padding(3.25)
                    .ofForm(.drop, piece.activity, motion)
                    .accessibilityElement()
                    .accessibilityLabel(Text(ActivityText.title(piece.activity)))
            case .card: card.ofForm(.card, piece.activity, motion)
            case .full: full.ofForm(.full, piece.activity, motion)
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    words(song.title, size: 13, weight: .semibold, color: LiltStyle.primary)
                    if !byline.isEmpty { words(byline, size: 11.5, weight: .medium, color: LiltStyle.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if piece.isUnderPointer { PieceButtons(piece: piece, commands: commands) }
            }
            .frame(height: 31)
            HStack(spacing: 10) { transport(small: 24, large: 28) }
        }
        .padding(.leading, 84)
        .padding(.trailing, 14)
        .frame(maxHeight: .infinity)
        .overlay {
            PieceProgress(line: line, edge: CardRim(radius: PieceShape.card.radius - 2.5), length: CardRim.length(.card), tint: tint, width: 1.5).padding(2.5)
        }
    }

    private var full: some View {
        // VoiceOver has no pointer to bring them up with.
        let shows = piece.isUnderPointer || voiceOver
        return ZStack(alignment: .bottom) {
            LinearGradient(stops: [.init(color: .clear, location: shows ? 0 : 0.45), .init(color: .black.opacity(shows ? 0.6 : 0.5), location: shows ? 0.5 : 0.75), .init(color: .black.opacity(0.86), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 1) {
                    words(song.title, size: 16, weight: .semibold, color: LiltStyle.primary, lines: 2)
                    if !byline.isEmpty { words(byline, size: 12.5, weight: .medium, color: Color.white.opacity(0.78)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if shows {
                    VStack(spacing: 9) {
                        Scrubber(content: song, tint: tint, tintsProgress: accent != nil) { actions?.media(.seek($0)) }.frame(height: 16)
                        HStack(spacing: 20) { transport(small: 32, large: 38) }.frame(maxWidth: .infinity)
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, shows ? 15 : 17)
        }
        .overlay(alignment: .topTrailing) { PieceButtons(piece: piece, commands: commands, onPicture: true).padding(12) }
        .animation(.easeOut(duration: motion?.reduceMotion == true ? 0.1 : 0.2), value: shows)
    }

    private func words(_ text: String, size: CGFloat, weight: Font.Weight, color: Color, lines: Int = 1) -> some View {
        InPlaceSwap(key: text) {
            Text(text).font(.system(size: size, weight: weight)).foregroundStyle(color).lineLimit(lines).truncationMode(.tail)
        }
    }

    @ViewBuilder private func transport(small: CGFloat, large: CGFloat) -> some View {
        Button { actions?.media(.previous) } label: { Image(systemName: "backward.fill") }
            .buttonStyle(IslandButtonStyle(size: small))
            .accessibilityLabel("Previous track")
        Button { actions?.media(.togglePlayPause) } label: {
            Image(systemName: song.isPlaying ? "pause.fill" : "play.fill").modifier(SymbolChange())
        }
        .buttonStyle(IslandButtonStyle(size: large, prominent: true))
        .accessibilityLabel(song.isPlaying ? "Pause" : "Play")
        Button { actions?.media(.next) } label: { Image(systemName: "forward.fill") }
            .buttonStyle(IslandButtonStyle(size: small))
            .accessibilityLabel("Next track")
    }
}

// MARK: - Timers

private struct TimerPiece: View {
    let piece: PieceState
    let timer: TimerContent
    let commands: PieceCommands
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandActions) private var actions

    private var tint: Color { accent ?? LiltStyle.tint(for: timer) }
    private var id: ActivityID { piece.activity.id }
    private var name: String { PageLabel(page: .activity(id), activity: piece.activity).title }

    var body: some View {
        // One ring for every form, as the cover of a song.
        let ring: (side: Double, width: Double, x: Double) = switch piece.form {
        case .drop: (52, 3.5, 0)
        case .card: (52, 4.5, 16 + 26 - PieceShape.card.width / 2)
        case .full: (186, 9, 0)
        }
        ZStack {
            dial(ring.width).frame(width: ring.side, height: ring.side).offset(x: ring.x).accessibilityHidden(true)
            switch piece.form {
            case .drop:
                Group {
                    if timer.isFinished {
                        Image(systemName: "checkmark").font(.system(size: 17, weight: .bold)).foregroundStyle(tint)
                    } else {
                        TimerText(timer: timer, font: .system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(timer.isPaused ? LiltStyle.secondary : LiltStyle.primary)
                            .minimumScaleFactor(0.6)
                            .frame(width: 41)
                    }
                }
                .ofForm(.drop, piece.activity, motion)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(name))
            case .card: card.ofForm(.card, piece.activity, motion)
            case .full: full.ofForm(.full, piece.activity, motion)
            }
        }
    }

    private func dial(_ width: Double) -> some View {
        Group {
            if let beat = timer.beat {
                TimelineView(.periodic(from: beat, by: 1)) { ProgressRing(progress: timer.progress(at: $0.date), color: tint, lineWidth: width, slidesWith: timer) }
            } else {
                ProgressRing(progress: timer.progress(at: .now), color: tint, lineWidth: width, slidesWith: timer)
            }
        }
        .opacity(timer.isStopped ? 0.4 : 1)
    }

    private var card: some View {
        HStack(spacing: 6) {
            Image(systemName: timer.isFinished ? "checkmark" : timer.symbol)
                .font(.system(size: 16, weight: .bold)).foregroundStyle(tint)
                .frame(width: 52)
                .accessibilityHidden(true)
                .padding(.trailing, 6)
            VStack(alignment: .leading, spacing: 0) {
                if timer.isFinished, timer.focus != nil {
                    // What comes next is a long button, which has a line of its own.
                    Text("\(name) done").font(.system(size: 13, weight: .semibold)).foregroundStyle(LiltStyle.primary).lineLimit(1)
                    nextPhase.padding(.top, 5)
                } else {
                    TimerText(timer: timer, font: .system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(LiltStyle.primary).minimumScaleFactor(0.6)
                    label(size: 11.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            controls(small: 26, large: 30, hasNextPhase: false)
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .cardButtons(piece, commands)
    }

    private var full: some View {
        VStack(spacing: 3) {
            label(size: 12).frame(maxWidth: 104)
            TimerText(timer: timer, font: .system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(LiltStyle.primary).minimumScaleFactor(0.6).frame(maxWidth: 140)
            HStack(spacing: 7) { controls(small: 28, large: 32) }.padding(.top, 5)
        }
        .overlay(alignment: .top) { PieceButtons(piece: piece, commands: commands).offset(y: -27) }
    }

    private func label(size: CGFloat) -> some View {
        let state = switch timer.phase {
        case .running: name
        case .paused: "Paused"
        case .finished: name
        case .stopped: "Stopped"
        }
        return InPlaceSwap(key: state, alignment: .leading) {
            Text(state).font(.system(size: size, weight: .medium)).foregroundStyle(LiltStyle.secondary).lineLimit(1)
        }
    }

    @ViewBuilder private var nextPhase: some View {
        if let focus = timer.focus {
            Button(focus.nextActionTitle) { actions?.advanceFocus(id) }
                .buttonStyle(PillButtonStyle(tint: LiltStyle.tint(for: timer)))
                .fixedSize()
        }
    }

    @ViewBuilder private func controls(small: CGFloat, large: CGFloat, hasNextPhase: Bool = true) -> some View {
        switch timer.phase {
        case .running, .paused:
            Button { actions?.extendTimer(id, 60) } label: { Text("+1").font(.system(size: small * 0.4, weight: .bold, design: .rounded)) }
                .buttonStyle(IslandButtonStyle(size: small))
                .help("Add a minute")
                .accessibilityLabel("Add a minute to \(name)")
            Button { actions?.toggleTimer(id) } label: { Image(systemName: timer.isPaused ? "play.fill" : "pause.fill").modifier(SymbolChange()) }
                .buttonStyle(IslandButtonStyle(size: large, prominent: true))
                .accessibilityLabel(timer.isPaused ? "Resume \(name)" : "Pause \(name)")
        case .finished:
            if hasNextPhase { nextPhase }
        case .stopped:
            Button("Undo") { actions?.undoTimer() }.buttonStyle(PillButtonStyle()).fixedSize().accessibilityLabel("Undo stopping \(name)")
        }
        /// Stop keeps its place so that a second click cannot reach Undo.
        Button { if !timer.isStopped { actions?.endActivity(id) } } label: { Image(systemName: "xmark") }
            .buttonStyle(IslandButtonStyle(size: small))
            .help(timer.isFinished ? "Dismiss" : "Stop")
            .accessibilityLabel(timer.isFinished ? "Dismiss \(name)" : "Stop \(name)")
            .opacity(timer.isStopped ? 0.4 : 1)
            .accessibilityHidden(timer.isStopped)
    }
}

// MARK: - Agents

private struct AgentPiece: View {
    let piece: PieceState
    let board: AgentBoard
    let commands: PieceCommands
    let actions: IslandActions
    /// The agent picked on the page, which may not be the one in front while another waits. As on the open island.
    @LocalState private var viewed: AgentSessionKey?
    /// Its lists open and close apart from those on the island.
    @LocalState private var desk = AgentDesk(takesWords: false)
    @Environment(\.islandMotion) private var motion

    private var session: AgentSession { board.front }
    private var page: AgentBoard { viewed.flatMap { key in board.sessions.contains { $0.key == key } ? board.showing(key) : nil } ?? board }

    var body: some View {
        ZStack {
            switch piece.form {
            case .drop: drop.ofForm(.drop, piece.activity, motion)
            case .card: card.ofForm(.card, piece.activity, motion)
            case .full: full.ofForm(.full, piece.activity, motion)
            }
        }
        .onChange(of: board) { old, new in viewed = viewed.flatMap { new.stillViewed($0, since: old) } }
        .onChange(of: piece.form) { viewed = nil }
        .onChange(of: page.front.request?.asks) { commands.answersChanged() }
    }

    private var drop: some View {
        AgentPip(session: session, size: 38)
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Image(systemName: badge.symbol)
                        .font(.system(size: 9, weight: .heavy)).foregroundStyle(Color.black)
                        .frame(width: 17, height: 17)
                        .background(Circle().fill(badge.color))
                        .overlay(Circle().strokeBorder(Color.black, lineWidth: 1.5).padding(-1.5))
                        .offset(x: 3, y: 2)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text(AgentWords.spoken(board)))
    }

    private var badge: (symbol: String, color: Color)? {
        switch session.phase {
        case .waiting, .calling: ("hand.raised.fill", LiltStyle.lowPower)
        case .finished: ("checkmark", LiltStyle.charging)
        case .failed: ("xmark", LiltStyle.warning)
        case .ready, .thinking, .working: nil
        }
    }

    private var card: some View {
        HStack(spacing: 11) {
            AgentPip(session: session, size: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.project).font(.system(size: 14, weight: .semibold)).foregroundStyle(LiltStyle.primary).lineLimit(1).truncationMode(.middle)
                let status = AgentWords.status(session)
                InPlaceSwap(key: status, alignment: .leading) {
                    Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(AgentWords.color(session.phase)).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Nothing is answered here: a card has no room for all that is asked.
            if session.request != nil {
                Button("Read", action: commands.read).buttonStyle(PillButtonStyle(tint: LiltStyle.lowPower)).fixedSize()
                    .accessibilityLabel(Text("Read what \(session.key.agent.displayName) asks"))
            } else {
                AgentCompactTrailing(board: board).accessibilityHidden(true)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .cardButtons(piece, commands)
    }

    /// The agents' page of the open island, at its size, so all that it shows of a request is here too.
    private var full: some View {
        AgentExpanded(activity: piece.activity, board: page) { event in
            guard case .showAgent(let key, _) = event else { return }
            viewed = key
            actions.performAction(piece.activity.id, AgentAction.focus(key).id)
        }
        .environment(\.agentDesk, desk)
        .padding(EdgeInsets(top: PieceShape.agentInset.top, leading: PieceShape.agentInset.side, bottom: PieceShape.agentInset.bottom, trailing: PieceShape.agentInset.side))
        .overlay(alignment: .top) { PieceButtons(piece: piece, commands: commands).scaleEffect(0.72, anchor: .top).padding(.top, 3) }
    }
}

// MARK: - The rest

private struct GenericPiece: View {
    let piece: PieceState
    let generic: GenericContent
    let commands: PieceCommands
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandActions) private var actions

    private var tint: Color { accent ?? LiltStyle.accent(generic.accent) }

    var body: some View {
        ZStack {
            if piece.form == .drop {
                ZStack {
                    PieceProgress(line: piece.activity.content.progressLine, edge: Dial(), length: 160, tint: tint, width: 3.5).padding(5)
                    symbol(size: 19)
                }
                .ofForm(.drop, piece.activity, motion)
                .accessibilityElement()
                .accessibilityLabel(Text(generic.title))
            } else {
                card.ofForm(.card, piece.activity, motion)
            }
        }
    }

    private func symbol(size: CGFloat) -> some View {
        Image(systemName: generic.symbol).font(.system(size: size, weight: .semibold)).symbolRenderingMode(.hierarchical)
            .foregroundStyle(LiltStyle.accent(generic.accent)).accessibilityHidden(true)
    }

    private var card: some View {
        HStack(spacing: 12) {
            symbol(size: 20)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(LiltStyle.accent(generic.accent).opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                InPlaceSwap(key: generic.title) {
                    Text(generic.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(LiltStyle.primary)
                }
                .lineLimit(generic.subtitle == nil && generic.actions.isEmpty ? 2 : 1)
                if let subtitle = generic.subtitle {
                    InPlaceSwap(key: subtitle) {
                        Text(subtitle).font(.system(size: 11.5, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                    }
                    .lineLimit(generic.actions.isEmpty ? 2 : 1)
                }
                if !generic.actions.isEmpty {
                    HStack(spacing: 6) { ForEach(generic.actions.prefix(2)) { ActionButton(activityID: piece.activity.id, action: $0, compact: true) } }
                        .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let target = generic.countdownTo {
                Text(timerInterval: .countdown(to: target), countsDown: true)
                    .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(LiltStyle.accent(generic.accent)).fixedSize()
            }
            Button { actions?.endActivity(piece.activity.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(IslandButtonStyle(size: 24))
                .help("Dismiss")
                .accessibilityLabel("Dismiss \(generic.title)")
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(maxHeight: .infinity)
        .overlay {
            PieceProgress(line: piece.activity.content.progressLine, edge: CardRim(radius: PieceShape.card.radius - 2.5), length: CardRim.length(.card), tint: tint, width: 2).padding(3)
        }
        .cardButtons(piece, commands)
    }
}

private extension TimerContent {
    var isPaused: Bool { if case .paused = phase { true } else { false } }
}
