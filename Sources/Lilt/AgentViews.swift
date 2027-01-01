import LiltCore
import SwiftUI

// MARK: - The closed island

/// The right wing: the score of the session in front, or why the island asks for the user.
struct AgentCompactTrailing: View {
    let board: AgentBoard

    var body: some View {
        let session = board.front
        ZStack(alignment: .trailing) {
            switch session.phase {
            case _ where board.playback != nil: TuneWing(playback: board.playback)
            case .waiting, .calling:
                AgentMark(symbol: board.waiting > 1 ? "\(min(board.waiting, 50)).circle.fill" : session.phase == .calling ? "bell.fill" : "hand.raised.fill",
                          color: LiltStyle.lowPower)
            case .finished: AgentMark(symbol: "checkmark", color: LiltStyle.charging)
            case .failed: AgentMark(symbol: "xmark", color: LiltStyle.warning)
            case .ready, .thinking, .working:
                AgentScore(steps: session.steps, isLive: session.phase.isBusy, places: 8, height: 16)
            }
        }
    }
}

private struct AgentMark: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(color)
            .transition(.scale(scale: 0.4).combined(with: .opacity))
    }
}

/// Pip as one session.
struct AgentPip: View {
    let session: AgentSession
    let size: CGFloat
    var isTiny = false
    /// Its last turn plays as a tune, and Pip dances to it.
    var playback: AgentPlayback?

    var body: some View {
        TimelineView(.explicit(playback?.changes ?? [.distantPast])) { context in
            let heard = playback?.heard(at: context.date)
            PipView(mood: heard?.mood ?? session.phase.mood, tint: session.key.agent.tint, size: size, isTiny: isTiny, beat: heard?.beat ?? session.steps.last?.id ?? 0)
        }
    }
}

// MARK: - The open page

struct AgentExpanded: View {
    let activity: Activity
    let board: AgentBoard
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.agentSlide) private var slide
    @Environment(\.displayScale) private var displayScale
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let distance = IslandLayout.agentDistance(openSize: openSize)
        let shown = [(place: 0, agent: board.focus)] + (slide?.beside.map { (place: $0.key, agent: $0.value) } ?? [])
        HStack(spacing: openSize.scale(IslandLayout.agentFacesGap)) {
            ZStack {
                ForEach(shown, id: \.agent) { place, agent in
                    let y = (Double(place) + (slide?.offset ?? 0)) * distance
                    AgentCard(activity, board: board.showing(agent), isFront: place == 0, slides: slide != nil) { send(.editing($0)) }
                        // As pages slide: each frame says where it is, in whole pixels.
                        .animation(nil) { $0.offset(y: (y * displayScale).rounded() / displayScale) }
                        .allowsHitTesting(place == 0)
                        .accessibilityHidden(place != 0)
                        .transition(slide == nil ? .pageSwap(motion ?? MotionSystem()) : .identity)
                }
            }
            .mask { AgentSlideEdges(slide: slide) }
            if board.sessions.count > 1 { AgentRail(board: board, send: send) }
        }
    }
}

/// Where a card that slides goes out of sight: softly, under the row beside the notch and at the page's lower end.
private struct AgentSlideEdges: View {
    let slide: AgentSlide?
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        // At rest nothing is cut off, also not what stands out from the card, such as a Pip that hops.
        let room = openSize.scale(IslandLayout.pageBottom)
        if let slide {
            // A card that has hardly moved has hardly a soft edge, so none appears from one frame to the next.
            let edge = min(room, abs(slide.offset) * IslandLayout.agentDistance(openSize: openSize))
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: edge)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: edge)
            }
            .padding(.horizontal, -room)
            // From the row beside the notch to the island's lower end, so a card comes and goes there and not on its way.
            .padding(.top, -openSize.scale(IslandLayout.pageTop))
            .padding(.bottom, -room)
        } else {
            Color.black.padding(-2 * room)
        }
    }
}

/// All there is to see of one agent.
private struct AgentCard: View {
    let activity: Activity
    let board: AgentBoard
    let isFront: Bool, slides: Bool
    /// The text field has the keyboard, or gave it back.
    let editing: (Bool) -> Void

    init(_ activity: Activity, board: AgentBoard, isFront: Bool, slides: Bool, editing: @escaping (Bool) -> Void) {
        var activity = activity
        activity.content = .agents(board)
        (self.activity, self.board, self.isFront, self.slides, self.editing) = (activity, board, isFront, slides, editing)
    }

    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.agentDesk) private var desk
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let session = board.front, isWriting = isFront && desk?.writingTo == session.key
        VStack(alignment: .leading, spacing: openSize.scale(IslandLayout.agentGap)) {
            AgentHeader(activity: activity, board: board, isFront: isFront, slides: slides).frame(height: openSize.scale(IslandLayout.agentHeader))
            if let request = session.request, let question = request.question {
                AgentQuestionCard(activity: activity, board: board, question: question, isWriting: isWriting, editing: editing)
            } else {
                AgentStageCard(stage: session.stage, request: session.request, listing: shown(of: session), tools: tools(of: session), scrolls: true,
                               scale: { openSize.scale($0) }, lines: 6, wordLines: 5)
                    .environment(\.agentLinePress, press(in: session))
                    .frame(maxHeight: .infinity)
                    .modifier(TuneCurtain(playback: board.playback))
                ZStack(alignment: .bottom) {
                    if isWriting {
                        AgentReplyBar(session: session, editing: editing).transition(.textReplace(motion ?? MotionSystem()))
                    } else {
                        AgentFooter(activity: activity, board: board, list: shown(of: session)?.list) { desk?.toggle($0, of: session.key) }
                            .frame(height: openSize.scale(28))
                            .transition(.textReplace(motion ?? MotionSystem()))
                    }
                }
                // The words take the rows they need, and the card has the rest.
                .layoutPriority(1)
            }
        }
        // The work comes back once the agent asked something, and when the page opens again.
        .onChange(of: session.request?.id) { if isFront, session.request != nil { desk?.closeList() } }
        .onDisappear {
            guard isFront else { return }
            desk?.closeList()
            if desk?.writingTo == session.key { desk?.stopWriting() }
        }
    }

    /// What a press on a line of the change does: the next words are about it.
    private func press(in session: AgentSession) -> AgentLinePress? {
        var stage = session.stage
        if case .permission(let call, _) = session.request?.subject { stage = call.stage }
        guard isFront, session.reach != nil, let desk, desk.takesWords, case .diff(let diff) = stage, let file = diff.files.first else { return nil }
        return AgentLinePress(chosen: desk.writingTo == session.key ? desk.draft(for: session.key).line : nil, file: file.path(in: session.folder)) { desk.write(to: session, about: $0) }
    }

    /// Nothing covers what the agent asks.
    private func shown(of session: AgentSession) -> AgentListing? {
        guard session.request == nil else { return nil }
        return switch desk?.list(of: session.key) {
        case .tasks: session.tasks.map { .tasks($0) }
        case .files: session.diff.files.isEmpty ? nil : .files(session.diff.files, folder: session.folder, place: session.place)
        case nil: nil
        }
    }

    private func tools(of session: AgentSession) -> [AgentCardTools.Tool] {
        var stage = session.stage
        if case .permission(let call, _) = session.request?.subject { stage = call.stage }
        return switch stage {
        case .command(let command): [.copy(command.text, name: "Command")]
        // While it asks, a file that will move is still where it was.
        case .diff(let diff): diff.files.first { session.request != nil || !$0.isDeleted }.map { [.open(session.request == nil ? $0.path : $0.oldPath ?? $0.path, line: diff.firstLine, session.place)] } ?? []
        case .message where session.request == nil: session.answer.map { [.copy($0, name: "Answer")] } ?? []
        default: []
        }
    }
}

/// Who works on what, for how long, and how much is left.
private struct AgentHeader: View {
    let activity: Activity
    let board: AgentBoard
    let isFront: Bool, slides: Bool
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let session = board.front
        let pip = MorphMetrics.size(.symbol, template: .agents, stage: .expanded, openSize: openSize)
        HStack(spacing: openSize.scale(10)) {
            // One Pip travels between the wings and the page. Those of cards that slide stay in their cards.
            ZStack { if isFront { SharedSlot(activity: activity, role: .symbol, stage: .expanded) } }
                .frame(width: pip.width, height: pip.height)
                .overlay {
                    // The same view as `MorphLayer` draws, or it would jump a pixel at some sizes.
                    if slides { SharedElement(activity: activity, role: .symbol, stage: .expanded) }
                }
            VStack(alignment: .leading, spacing: openSize.scale(1)) {
                HStack(spacing: openSize.scale(6)) {
                    Text(session.project).font(.system(size: openSize.scale(15), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                        .layoutPriority(1)
                    if let branch = session.branch {
                        AgentChip(symbol: "arrow.triangle.branch", text: branch).truncationMode(.middle)
                    }
                }
                .lineLimit(1)
                let status = AgentWords.status(session)
                HStack(spacing: openSize.scale(6)) {
                    InPlaceSwap(key: status, alignment: .leading) {
                        Text(status).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(AgentWords.color(session.phase)).lineLimit(1)
                    }
                    .layoutPriority(1)
                    if let model = session.model {
                        // All of the name, or none of it when the line is full.
                        ViewThatFits(in: .horizontal) {
                            Text(model).font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.tertiary).fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .accessibilityLabel(Text("Model \(model)"))
                    }
                }
            }
            .offset(x: board.isPipAway(motion) ? -pip.width - openSize.scale(10) : 0)
            .animation(.snappy(duration: 0.32), value: board.isPipAway(motion))
            Spacer(minLength: 0)
            AgentVitals(session: session, limits: board.frontLimits)
            // Where the time stands while it works. A question keeps all of its own row, so the user's own answer starts up here.
            if session.request?.question != nil, session.reach != nil { AgentReplyButton(session: session, size: openSize.scale(24)) }
            if let action = board.answerElsewhere {
                Button { actions?.performAction(activity.id, action.id) } label: {
                    Image(systemName: "arrow.up.forward").font(.system(size: openSize.scale(10.5), weight: .bold))
                }
                .buttonStyle(AgentButtonStyle(isMain: false, isDanger: false, height: openSize.scale(24), size: openSize.scale(11), fills: false, isRound: true))
                .help(action.title)
                .accessibilityLabel(Text(action.title))
            }
        }
    }
}

private struct AgentChip: View {
    let symbol: String
    let text: String
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(3)) {
            Image(systemName: symbol).font(.system(size: openSize.scale(8), weight: .bold))
            Text(text).font(.system(size: openSize.scale(10.5), weight: .medium, design: .monospaced))
        }
        .foregroundStyle(LiltStyle.secondary)
        .padding(.horizontal, openSize.scale(6))
        .frame(height: openSize.scale(17))
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

/// The time of the turn, how full the agent's memory is, and how much of the plan is used.
private struct AgentVitals: View {
    let session: AgentSession
    let limits: AgentLimits?
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(10)) {
            if let window = limits?.tightest(at: Date()), window.used(at: Date()) >= 0.5 {
                gauge(window.used(at: Date()), label: window.name, help: "\(window.name) limit: \(percent(window.used)) used, resets \(window.resetsAt.formatted(date: .omitted, time: .shortened))")
            }
            if let context = session.context { gauge(context, label: percent(context), help: "Its memory is \(percent(context)) full") }
            if session.phase.isBusy {
                TimelineView(.periodic(from: session.turnStartedAt, by: 1)) { time($0.date) }
            }
        }
    }

    private func time(_ date: Date) -> some View {
        Text(Duration.seconds(session.turnLength(at: date).rounded(.down)), format: .time(pattern: session.turnLength(at: date) >= 3600 ? .hourMinuteSecond : .minuteSecond))
            .font(.system(size: openSize.scale(12), weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(LiltStyle.secondary)
            .fixedSize()
    }

    private func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    private func gauge(_ share: Double, label: String, help: String) -> some View {
        HStack(spacing: openSize.scale(4)) {
            ProgressRing(progress: share, color: share >= 0.9 ? LiltStyle.warning : share >= 0.75 ? LiltStyle.lowPower : LiltStyle.primary, lineWidth: openSize.scale(2.2))
                .frame(width: openSize.scale(12), height: openSize.scale(12))
            Text(label).font(.system(size: openSize.scale(10.5), weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(LiltStyle.secondary)
        }
        .fixedSize()
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(help))
    }
}

/// The score of the turn, what it changed, and the buttons.
private struct AgentFooter: View {
    let activity: Activity
    let board: AgentBoard
    /// The list the card shows.
    let list: AgentDesk.List?
    let toggle: (AgentDesk.List) -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let session = board.front
        HStack(spacing: openSize.scale(12)) {
            AgentScorePlayer(activity: activity.id, board: board)
            if session.request != nil {
                if session.diff.hasChanges { AgentDiffCount(added: session.diff.added, removed: session.diff.removed, size: openSize.scale(12)) }
            } else {
                HStack(spacing: 0) {
                    if session.diff.hasChanges {
                        AgentToggle(isOn: list == .files, help: "What it changed", toggle: { toggle(.files) }) {
                            HStack(spacing: openSize.scale(6)) {
                                AgentDiffCount(added: session.diff.added, removed: session.diff.removed, size: openSize.scale(12))
                                // Files that only went or moved have no lines to count.
                                if session.diff.files.count > 1 || session.diff.added + session.diff.removed == 0 { AgentFileCount(files: session.diff.files.count) }
                            }
                        }
                    }
                    if let tasks = session.tasks {
                        AgentToggle(isOn: list == .tasks, help: tasks.current.map { "Now: \($0)" } ?? "Its to-do list", toggle: { toggle(.tasks) }) { AgentTaskCount(tasks: tasks) }
                    }
                }
                // Their own room to press takes the place of the gaps beside them.
                .padding(.horizontal, session.diff.hasChanges || session.tasks != nil ? -openSize.scale(7) : 0)
            }
            if session.helpers > 0 { AgentChip(symbol: "person.2.fill", text: "\(session.helpers)") }
            if !session.remarks.isEmpty { AgentWaitingWords(session: session) }
            HStack(spacing: openSize.scale(7)) {
                if session.reach != nil { AgentReplyButton(session: session, size: openSize.scale(28)) }
                ForEach(Array(board.actions.enumerated()), id: \.element.id) { index, action in
                    AgentButton(activity: activity.id, action: action, isMain: index == 0 && session.request != nil, height: openSize.scale(28), size: openSize.scale(12))
                        .fixedSize()
                }
            }
        }
    }
}

struct AgentDiffCount: View {
    let added: Int, removed: Int
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.35) {
            if added > 0 { Text("+\(added)").foregroundStyle(AgentWork.edit.color) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(LiltStyle.warning) }
        }
        .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
        .contentTransition(.numericText())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(added) lines added, \(removed) removed"))
    }
}

/// A count below the card that opens the list behind it.
private struct AgentToggle<Label: View>: View {
    let isOn: Bool
    let help: String
    let toggle: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        Button(action: toggle) { label.padding(.horizontal, openSize.scale(7)).frame(height: openSize.scale(24)) }
            .buttonStyle(AgentToggleStyle(isOn: isOn))
            .help(help)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct AgentToggleStyle: ButtonStyle {
    let isOn: Bool
    @LocalState private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Capsule().fill(Color.white.opacity(isOn ? 0.16 : isHovered ? 0.09 : 0)))
            .contentShape(Capsule())
            .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.95))
            .onHover { isHovered = $0 }
    }
}

private struct AgentFileCount: View {
    let files: Int
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(2.5)) {
            Image(systemName: "doc").font(.system(size: openSize.scale(9), weight: .semibold))
            Text("\(files)").font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
        }
        .foregroundStyle(LiltStyle.secondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(files == 1 ? "in 1 file" : "in \(files) files"))
    }
}

private struct AgentTaskCount: View {
    let tasks: AgentTasks
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(4)) {
            ProgressRing(progress: Double(tasks.done) / Double(max(1, tasks.total)), color: AgentWork.edit.color, lineWidth: openSize.scale(2.2))
                .frame(width: openSize.scale(12), height: openSize.scale(12))
            Text("\(tasks.done)/\(tasks.total)").font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(LiltStyle.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(tasks.done) of \(tasks.total) tasks done"))
    }
}

/// All sessions, one small Pip each. A click brings one in front.
private struct AgentRail: View {
    let board: AgentBoard
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.agentSlide) private var slide
    @Environment(\.islandMotion) private var motion

    private static let face = 34.0, gap = 4.0

    /// How much of the light behind the faces is on this one. It goes along with the cards.
    private func light(on agent: AgentSessionKey) -> Double {
        slide?.share(of: agent, front: board.focus) ?? (agent == board.focus ? 1 : 0)
    }

    /// Which face the light is behind, or between which two.
    private var lit: Double {
        board.sessions.enumerated().reduce(0) { $0 + Double($1.offset) * light(on: $1.element.key) }
    }

    var body: some View {
        ScrollViewReader { faces in
            ScrollView(.vertical, showsIndicators: false) { list }
                .onAppear { faces.scrollTo(board.focus) }
                .onChange(of: board.focus) {
                    let shift = (motion ?? MotionSystem()).spring(.shift)
                    withAnimation(motion?.reduceMotion == true ? nil : .spring(response: shift.response, dampingFraction: shift.dampingRatio)) {
                        faces.scrollTo(board.focus)
                    }
                }
        }
        .frame(width: openSize.scale(IslandLayout.agentFaces))
    }

    private var list: some View {
        VStack(spacing: openSize.scale(Self.gap)) {
            ForEach(board.sessions) { session in
                let isFront = session.key == board.focus
                Button { send(.showAgent(session.key, drawn: slide?.offset ?? 0)) } label: {
                    AgentPip(session: session, size: openSize.scale(24))
                        .opacity(session.isQuiet ? 0.55 + 0.45 * light(on: session.key) : 1)
                        .frame(width: openSize.scale(IslandLayout.agentFaces), height: openSize.scale(Self.face))
                        .overlay(alignment: .topTrailing) {
                            if session.phase.needsUser { Circle().fill(LiltStyle.lowPower).frame(width: openSize.scale(7), height: openSize.scale(7)).padding(openSize.scale(3)) }
                        }
                }
                .buttonStyle(AgentRailStyle())
                .help("\(session.key.agent.displayName) on \(session.project)")
                .accessibilityLabel(Text("\(session.key.agent.displayName) on \(session.project), \(AgentWords.status(session))"))
                .accessibilityAddTraits(isFront ? .isSelected : [])
                .id(session.key)
            }
        }
        .background(alignment: .top) {
            RoundedRectangle(cornerRadius: openSize.scale(10), style: .continuous).fill(Color.white.opacity(0.13))
                .frame(height: openSize.scale(Self.face))
                .offset(y: lit * openSize.scale(Self.face + Self.gap))
                .jumpsWithReduceMotion()
        }
    }
}

private struct AgentRailStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).modifier(PressDip(isPressed: configuration.isPressed, scale: 0.9))
    }
}

// MARK: - The stage

/// What the agent does, drawn as the thing it is: the change, the command with the end of its output, or words.
struct AgentStageCard: View {
    let stage: AgentStage
    /// Comes before what the agent did last, and before a list.
    var request: AgentRequest?
    var listing: AgentListing?
    var tools: [AgentCardTools.Tool] = []
    /// The page shows all of a request, however long. The pop-up shows all of it or its beginning.
    var scrolls = false
    let scale: (Double) -> Double
    /// The most lines of code, and of words, it has room for.
    let lines: Int, wordLines: Int
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandActions) private var actions
    @LocalState private var isHovered = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: scale(11), style: .continuous).fill(Color.white.opacity(0.055))
                .overlay { RoundedRectangle(cornerRadius: scale(11), style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 1) }
            if let request {
                Group {
                    if scrolls, !tools.isEmpty { AgentReview(request: request.subject, scale: scale).agentToolMenu(tools, actions) }
                    else if scrolls { AgentReview(request: request.subject, scale: scale) } else {
                        // A pop-up that shows only the beginning does not lay out the rest.
                        Color.clear.overlay(alignment: .top) { AgentReviewLines(request: request.subject, most: lines, scale: scale).padding(insets).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // Each request is a view of its own, however fast they come, so none is scrolled to where the one before was left.
                .id(request.id)
                .transition(.textReplace(motion ?? MotionSystem()))
            } else if let listing {
                AgentListingView(listing: listing, scale: scale)
                    .id(listing.list)
                    .transition(.textReplace(motion ?? MotionSystem()))
            } else {
                InPlaceSwap(key: stage.identity) {
                    let page = Group {
                        // On the page a text field that grows takes room from the card, which then shows fewer whole rows.
                        if scrolls { GeometryReader { card in whole(in: card.size.height) } } else { whole(in: nil) }
                    }
                    if tools.isEmpty { page } else { page.contentShape(Rectangle()).agentToolMenu(tools, actions) }
                }
                .transition(.textReplace(motion ?? MotionSystem()))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: scale(11), style: .continuous))
        // Never over a request: Allow covers what is seen, so nothing may lie on it.
        .overlay(alignment: .topTrailing) {
            if request == nil, listing == nil, !tools.isEmpty { AgentCardTools(tools: tools, shows: isHovered, scale: scale) }
        }
        .onHover { isHovered = $0 }
    }

    private var insets: EdgeInsets {
        EdgeInsets(top: scale(AgentPeek.cardPadding), leading: scale(AgentPeek.cardPadding + 1), bottom: scale(AgentPeek.cardPadding), trailing: scale(AgentPeek.cardPadding + 1))
    }

    private var isSmall: Bool { if case .tool = stage { true } else { false } }

    /// What the agent did last, in as many whole rows as fit.
    private func whole(in height: CGFloat?) -> some View {
        func rows(_ most: Int, _ row: Double) -> Int { height.map { min(most, max(1, Int(($0 - 2 * scale(AgentPeek.cardPadding)) / scale(row) + 0.1))) } ?? most }
        return VStack(alignment: .leading, spacing: 0) { content(lines: rows(lines, AgentPeek.lineHeight), wordLines: rows(wordLines, AgentPeek.wordHeight)) }
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isSmall ? .leading : .topLeading)
    }

    @ViewBuilder private func content(lines: Int, wordLines: Int) -> some View {
        switch stage {
        case .idle:
            words("Ready when you are.", color: LiltStyle.tertiary, most: wordLines)
        case .prompt(let text):
            HStack(alignment: .top, spacing: scale(7)) {
                Text("❯").foregroundStyle(LiltStyle.tertiary)
                words(text, color: LiltStyle.primary, most: wordLines)
            }
            .font(.system(size: scale(12.5), weight: .medium))
        case .message(let text): words(text, color: LiltStyle.primary.opacity(0.88), most: wordLines)
        case .failure(let text): words(text, color: LiltStyle.warning, most: wordLines)
        case .tool(let work, let name, let subject):
            HStack(spacing: scale(8)) {
                Image(systemName: work.symbol).font(.system(size: scale(13), weight: .semibold)).foregroundStyle(work.color).frame(width: scale(18))
                Text(subject.isEmpty ? name : subject).font(.system(size: scale(12), weight: .medium, design: subject.isEmpty ? .default : .monospaced))
                    .foregroundStyle(LiltStyle.primary).lineLimit(1).truncationMode(.middle)
            }
        case .diff(let diff):
            if let fate = diff.fate { words(fate, color: LiltStyle.primary, most: wordLines) } else { AgentDiffLines(diff: diff, scale: scale, lines: lines) }
        case .command(let command): AgentCommandLines(command: command, scale: scale, lines: lines)
        }
    }

    private func words(_ text: String, color: Color, most: Int) -> some View {
        Text(text).font(.system(size: scale(12.5), weight: .medium)).lineSpacing(scale(1)).foregroundStyle(color)
            .lineLimit(most)
            .textSelection(.disabled)
    }
}

/// All of a request in a card that scrolls, with a word about it when some of it is below the edge.
private struct AgentReview: View {
    let request: AgentRequest.Subject
    let scale: (Double) -> Double

    var body: some View {
        GeometryReader { card in
            let side = scale(AgentPeek.cardPadding + 1), edge = scale(AgentPeek.cardPadding), foot = scale(18)
            let warning: String? = if case .permission(_, let warning) = request { warning } else { nil }
            let needed = AgentPeek.rowsNeeded(by: request, width: (card.size.width - 2 * side) / scale(1), most: 60) ?? 0
            let room = card.size.height - 2 * edge
            let row = if case .plan = request { AgentPeek.wordHeight } else { AgentPeek.lineHeight }
            let isLong = Double(needed) * scale(row) > room - (warning == nil ? 0 : foot)
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    AgentReviewLines(request: request, scale: scale)
                        .padding(.horizontal, side).padding(.top, edge).padding(.bottom, isLong ? scale(12) : 0)
                }
                .scrollBounceBehavior(.basedOnSize)
                .mask { if isLong { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: scale(12)) } } else { Color.black } }
                if warning != nil || isLong {
                    HStack(spacing: scale(8)) {
                        if let warning { AgentWarning(text: warning, size: scale(11)) }
                        Spacer(minLength: 0)
                        if isLong {
                            Label("Scroll to read all of it", systemImage: "arrow.down").labelStyle(.titleAndIcon)
                                .font(.system(size: scale(11), weight: .semibold)).foregroundStyle(LiltStyle.secondary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, side).frame(height: foot).padding(.bottom, edge - scale(3))
                }
            }
        }
    }
}

/// Every line of a request, broken where it has to be and never cut. `AgentPeek.rowsNeeded` counts these rows.
struct AgentReviewLines: View {
    let request: AgentRequest.Subject
    /// Only this many lines, for the beginning of a long request.
    var most = Int.max
    let scale: (Double) -> Double

    /// The changed file, for the colours of its language.
    private var file: String {
        if case .permission(let call, _) = request, case .diff(let diff) = call.stage { diff.files.first?.name ?? diff.file } else { "" }
    }

    private enum Line {
        case words(String), command(String, isFirst: Bool), change(AgentDiffLine, row: Int, hasNumber: Bool, owner: String?), tool(AgentToolCall), detail(String)
    }

    var body: some View {
        // One list, because a lazy stack does not draw a second one whose rows have the same numbers.
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.prefix(most).enumerated()), id: \.offset) { _, line in row(line) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lines: [Line] {
        switch request {
        case .questions: return []
        case .plan(let plan): return plan.components(separatedBy: "\n").map(Line.words)
        case .permission(let call, _):
            let details = call.details.map(Line.detail)
            switch call.stage {
            case .command(let command):
                return command.text.components(separatedBy: "\n").enumerated().map { .command($1, isFirst: $0 == 0) } + details
            case .diff(let diff):
                let hasNumber = diff.lines.contains { $0.number != nil }
                return (diff.showsPath ? [.detail(diff.path)] : []) + zip(diff.lines, diff.owners).enumerated().map { .change($1.0, row: $0, hasNumber: hasNumber, owner: $1.1) } + details
            default: return [.tool(call)] + details
            }
        }
    }

    @ViewBuilder private func row(_ line: Line) -> some View {
        switch line {
        case .words(let text):
            whole { Text(text).font(.system(size: scale(12.5), weight: .medium)).foregroundStyle(LiltStyle.primary.opacity(0.9)) }
        case .command(let text, let isFirst):
            whole {
                Text("$").foregroundStyle(AgentWork.run.color).opacity(isFirst ? 1 : 0).accessibilityHidden(true)
                Text(code: text, of: "command.sh", as: .asked).foregroundStyle(LiltStyle.primary)
            }
            .font(.system(size: scale(11.5), weight: .semibold, design: .monospaced))
        case .change(let change, let row, let hasNumber, let owner):
            AgentDiffRow(line: change, row: row, file: owner ?? file, owner: owner, hasNumber: hasNumber, wraps: true, scale: scale)
        case .tool(let call):
            whole {
                Image(systemName: call.work.symbol).font(.system(size: scale(11), weight: .semibold)).foregroundStyle(call.work.color).frame(width: scale(16)).accessibilityHidden(true)
                Text(call.name).font(.system(size: scale(11.5), weight: .semibold, design: .monospaced)).foregroundStyle(LiltStyle.primary)
            }
        case .detail(let text):
            whole { Text(text).font(.system(size: scale(11), design: .monospaced)).foregroundStyle(LiltStyle.secondary) }
        }
    }

    private func whole(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: scale(7)) { content() }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: scale(AgentPeek.lineHeight), alignment: .leading)
    }
}

struct AgentWarning: View {
    let text: String
    let size: CGFloat

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .labelStyle(.titleAndIcon)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(LiltStyle.lowPower)
            .lineLimit(1)
    }
}

/// A change as in an editor: line numbers, and a tint behind what came and what went.
private struct AgentDiffLines: View {
    @Environment(\.agentLinePress) private var linePress
    let diff: AgentDiff
    let scale: (Double) -> Double
    let lines: Int

    var body: some View {
        let window = diff.window(lines, with: chosenRow), shown = Array(zip(window.indices, window).enumerated())
        let hasNumbers = diff.lines.contains { $0.number != nil }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown, id: \.offset) { _, line in
                AgentDiffRow(line: line.1, row: line.0, file: diff.file, hasNumber: hasNumbers, wraps: false, scale: scale)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(diff.file), \(diff.added) lines added, \(diff.removed) removed"))
        .accessibilityValue(Text(spoken(window)))
        .accessibilityActions {
            if let linePress {
                ForEach(shown.filter { $0.element.1.kind != .context }, id: \.offset) { _, line in
                    Button("Say something about: \(line.1.text.trimmingCharacters(in: .whitespaces))") { linePress.press(linePress.remark(line.1, row: line.0)) }
                }
            }
        }
    }

    /// The line the user writes about, unless the agent has gone on to another change since.
    private var chosenRow: Int? {
        guard let linePress, let row = linePress.chosen?.row, diff.lines.indices.contains(row), linePress.remark(diff.lines[row], row: row) == linePress.chosen else { return nil }
        return row
    }

    /// The lines on screen, as VoiceOver reads them.
    private func spoken(_ window: ArraySlice<AgentDiffLine>) -> String {
        window.map { line in
            let kind = switch line.kind { case .added: "Added"; case .removed: "Removed"; case .context: "Unchanged" }
            return "\(kind): \(line.text.trimmingCharacters(in: .whitespaces))"
        }.joined(separator: "\n")
    }
}

/// A press on a line of the change that is on the page.
struct AgentLinePress {
    /// The line the user writes about now.
    let chosen: AgentRemark.Line?
    /// The file, as the agent is told.
    let file: String
    let press: (AgentRemark.Line) -> Void

    /// - Parameter owner: The line's file, when it is not the first one of the change.
    func remark(_ line: AgentDiffLine, row: Int, of owner: String? = nil) -> AgentRemark.Line { AgentRemark.Line(file: owner ?? file, number: line.number, text: line.text, row: row) }
}

private struct AgentLinePressKey: EnvironmentKey {
    static let defaultValue: AgentLinePress? = nil
}

extension EnvironmentValues {
    var agentLinePress: AgentLinePress? {
        get { self[AgentLinePressKey.self] }
        set { self[AgentLinePressKey.self] = newValue }
    }
}

private struct AgentDiffRow: View {
    @Environment(\.agentLinePress) private var linePress
    @LocalState private var isHovered = false
    let line: AgentDiffLine
    let row: Int
    let file: String
    var owner: String?
    let hasNumber: Bool
    /// In a request, where no part of a line may be out of sight.
    let wraps: Bool
    let scale: (Double) -> Double

    var body: some View {
        let about = linePress.map { $0.remark(line, row: row, of: owner) }
        let isChosen = about != nil && linePress?.chosen == about, isMarked = isChosen || isHovered && linePress != nil
        HStack(alignment: .firstTextBaseline, spacing: scale(7)) {
            // The mark of a press stands where the number is, so it covers nothing of the line.
            Group {
                if hasNumber {
                    Text(line.number.map(String.init) ?? "").foregroundStyle(color.opacity(line.kind == .context ? 0.32 : 0.75)).lineLimit(1)
                        .frame(width: scale(27), alignment: .trailing)
                } else {
                    Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").foregroundStyle(color)
                }
            }
            .opacity(isMarked ? 0 : 1)
            .overlay(alignment: .trailing) {
                if isMarked { Image(systemName: "text.bubble.fill").font(.system(size: scale(9))).foregroundStyle(LiltStyle.primary).fixedSize() }
            }
            Text(code: line.text, of: file, as: wraps ? .asked : line.kind == .context ? .around : .shown).foregroundStyle(line.kind == .context ? LiltStyle.secondary : LiltStyle.primary)
                .fixedSize(horizontal: false, vertical: wraps)
        }
        .font(.system(size: scale(11), weight: .medium, design: .monospaced))
        .lineLimit(wraps ? nil : 1)
        .frame(maxWidth: .infinity, minHeight: scale(AgentPeek.lineHeight), maxHeight: wraps ? nil : scale(AgentPeek.lineHeight), alignment: .leading)
        .background {
            let edge = -scale(AgentPeek.cardPadding + 1)
            if line.kind != .context { Rectangle().fill(color.opacity(0.13)).padding(.horizontal, edge) }
            if isMarked { Rectangle().fill(Color.white.opacity(isChosen ? 0.16 : 0.09)).padding(.horizontal, edge) }
        }
        .modifier(LinePressing(press: about.flatMap { line in linePress.map { linePress in { linePress.press(line) } } }, isHovered: $isHovered))
    }

    /// Only a line on the page takes a press. On the pop-up a press opens the page.
    private struct LinePressing: ViewModifier {
        let press: (() -> Void)?
        @Binding var isHovered: Bool

        func body(content: Content) -> some View {
            if let press {
                content.contentShape(Rectangle()).onHover { isHovered = $0 }.onTapGesture(perform: press).help("Say something about this line")
                    .accessibilityAction(named: "Say something about this line", press)
            } else {
                content
            }
        }
    }

    private var color: Color {
        switch line.kind {
        case .added: AgentWork.edit.color
        case .removed: LiltStyle.warning
        case .context: LiltStyle.primary
        }
    }
}

private struct AgentCommandLines: View {
    let command: AgentCommand
    let scale: (Double) -> Double
    let lines: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: scale(7)) {
                Text("$").foregroundStyle(AgentWork.run.color)
                Text(code: command.text, of: "command.sh").foregroundStyle(LiltStyle.primary)
                    .lineLimit(command.output.isEmpty ? lines : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                switch command.outcome {
                case .running: EmptyView()
                case .succeeded: Image(systemName: "checkmark").foregroundStyle(LiltStyle.charging)
                case .failed: Image(systemName: "xmark").foregroundStyle(LiltStyle.warning)
                }
            }
            .font(.system(size: scale(11.5), weight: .semibold, design: .monospaced))
            .frame(minHeight: scale(AgentPeek.lineHeight))
            ForEach(Array(command.output.suffix(max(0, lines - 1)).enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: scale(11), design: .monospaced))
                    .foregroundStyle(command.outcome == .failed ? LiltStyle.warning.opacity(0.9) : LiltStyle.secondary)
                    .lineLimit(1)
                    // Signs of another font are taller than the line.
                    .frame(height: scale(AgentPeek.lineHeight))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Questions

private struct AgentQuestionCard: View {
    let activity: Activity
    let board: AgentBoard
    let question: AgentQuestion
    /// The user answers in their own words, so the field stands where the answers were.
    let isWriting: Bool
    let editing: (Bool) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let actions = board.actions, room = question.onPage
        VStack(alignment: .leading, spacing: openSize.scale(7)) {
            HStack(alignment: .center, spacing: openSize.scale(10)) {
                Text(question.text).font(.system(size: openSize.scale(room.letters), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                    .lineLimit(AgentPeek.mostQuestionRows).minimumScaleFactor(AgentPeek.smallestQuestion)
                Spacer(minLength: 0)
                // The last action of a question with several answers sends them.
                if question.allowsSeveral, !isWriting, let send = actions.last {
                    AgentButton(activity: activity.id, action: send, isMain: true, height: openSize.scale(28), size: openSize.scale(12)).fixedSize()
                }
            }
            .frame(height: openSize.scale(room.height))
            let rows = stride(from: 0, to: question.options.count, by: 2).map { Array($0..<min($0 + 2, question.options.count)) }
            if isWriting {
                VStack(alignment: .leading, spacing: openSize.scale(6)) {
                    // What the agent offered, since an answer often starts from it.
                    Text(question.options.map(\.label).joined(separator: "  ·  ")).font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.secondary).lineLimit(1)
                    AgentReplyBar(session: board.front, fills: true, editing: editing)
                }
                .transition(.textReplace(motion ?? MotionSystem()))
            } else {
                VStack(spacing: openSize.scale(6)) {
                    ForEach(rows, id: \.first) { row in
                        HStack(spacing: openSize.scale(6)) {
                            ForEach(row, id: \.self) { index in
                                AgentOption(activity: activity.id, action: actions[index], detail: question.options[index].detail,
                                            isPicked: board.front.request?.picked.contains(index) == true, scale: { openSize.scale($0) })
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                .transition(.textReplace(motion ?? MotionSystem()))
            }
        }
    }
}

/// One answer: its words, and below them what it means.
struct AgentOption: View {
    let activity: ActivityID
    let action: ActivityAction
    let detail: String
    let isPicked: Bool
    let scale: (Double) -> Double
    @Environment(\.islandActions) private var actions
    @Environment(\.selectedAction) private var selected

    var body: some View {
        Button { actions?.performAction(activity, action.id) } label: {
            HStack(spacing: scale(8)) {
                if let symbol = action.symbol { Image(systemName: symbol).font(.system(size: scale(12), weight: .semibold)).foregroundStyle(isPicked ? AgentWork.edit.color : LiltStyle.secondary) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(action.title).font(.system(size: scale(12), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                        .lineLimit(2).minimumScaleFactor(AgentPeek.smallestOption).layoutPriority(1)
                    if !detail.isEmpty { Text(detail).font(.system(size: scale(10.5), weight: .medium)).foregroundStyle(LiltStyle.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, scale(10))
        }
        .buttonStyle(AgentOptionStyle(isPicked: isPicked, isSelected: selected == action.id, radius: scale(9)))
        .help(detail)
        .accessibilityLabel(Text(detail.isEmpty ? action.title : "\(action.title). \(detail)"))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

private struct AgentOptionStyle: ButtonStyle {
    let isPicked: Bool, isSelected: Bool
    let radius: CGFloat
    @LocalState private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(Color.white.opacity(configuration.isPressed ? 0.24 : isPicked ? 0.18 : isHovered ? 0.16 : 0.09)))
            .overlay { shape.strokeBorder(isSelected ? LiltStyle.primary : Color.white.opacity(0.06), lineWidth: isSelected ? 2 : 1) }
            .contentShape(shape)
            .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.98))
            .onHover { isHovered = $0 }
    }
}

// MARK: - Buttons

/// An answer to an agent. The one that lets it go on is filled, so the eye finds it first.
struct AgentButton: View {
    let activity: ActivityID
    let action: ActivityAction
    let isMain: Bool
    let height: CGFloat, size: CGFloat
    var fills = false
    @Environment(\.islandActions) private var actions
    @Environment(\.selectedAction) private var selected

    var body: some View {
        Button { actions?.performAction(activity, action.id) } label: {
            HStack(spacing: size * 0.4) {
                if let symbol = action.symbol { Image(systemName: symbol).font(.system(size: size * 0.86, weight: .bold)).accessibilityHidden(true) }
                Text(action.title).lineLimit(1)
            }
        }
        .buttonStyle(AgentButtonStyle(isMain: isMain, isDanger: action.role == .destructive, height: height, size: size, fills: fills))
        .overlay { if selected == action.id { Capsule().strokeBorder(isMain ? AgentWork.search.color : LiltStyle.primary, lineWidth: 2) } }
        .accessibilityLabel(Text(action.title))
    }
}

struct AgentButtonStyle: ButtonStyle {
    let isMain: Bool, isDanger: Bool
    let height: CGFloat, size: CGFloat
    let fills: Bool
    var isRound = false
    @LocalState private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundStyle(isMain ? Color.black : isDanger && isHovered ? LiltStyle.warning : LiltStyle.primary)
            .padding(.horizontal, isRound ? 0 : size)
            .frame(maxWidth: fills ? .infinity : nil)
            .frame(width: isRound ? height : nil, height: height)
            .background(Capsule().fill(fill(isPressed: configuration.isPressed)))
            .contentShape(Capsule())
            .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.95))
            .onHover { isHovered = $0 }
    }

    private func fill(isPressed: Bool) -> Color {
        if isMain { return Color.white.opacity(isPressed ? 0.8 : isHovered ? 1 : 0.93) }
        return (isDanger && isHovered ? LiltStyle.warning : Color.white).opacity(isPressed ? 0.28 : isHovered ? 0.2 : 0.12)
    }
}

// MARK: - The peek

/// What drops below the wings when an agent asks, is done, or needs the user. Its measures are `AgentPeek`'s.
struct AgentPeekDetail: View {
    let activity: Activity
    let board: AgentBoard
    let peek: AgentPeek
    let width: Double
    let hovered: Bool
    let dismiss: () -> Void
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let session = board.front, request = session.request, actions = board.actions
        let shift = (motion ?? MotionSystem()).spring(.shift)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(session.project).font(.system(size: 13, weight: .semibold)).foregroundStyle(LiltStyle.primary).layoutPriority(1)
                Text(AgentWords.peek(session)).font(.system(size: 12, weight: .medium)).foregroundStyle(AgentWords.color(session.phase))
                Spacer(minLength: 0)
                if request == nil {
                    if session.diff.hasChanges { AgentDiffCount(added: session.diff.added, removed: session.diff.removed, size: 11.5) }
                    if let jump = actions.first {
                        AgentButton(activity: activity.id, action: jump, isMain: false, height: IslandLayout.peekActionSize.height, size: 11, fills: true)
                            .frame(width: AgentPeek.jumpWidth(jump.title))
                    }
                } else if board.waiting > 1 {
                    Text("1 of \(board.waiting)").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(LiltStyle.secondary)
                }
            }
            .lineLimit(1)
            // Makes room for the close button, which shows under the pointer.
            .padding(.leading, hovered ? 13 : 0)
            .jumpsWithReduceMotion()
            .animation(.spring(response: shift.response, dampingFraction: shift.dampingRatio), value: hovered)
            .frame(height: AgentPeek.titleHeight)
            .padding(.top, AgentPeek.titleTop)
            if peek.lines > 0 {
                AgentStageCard(stage: session.stage, request: request, scale: { $0 }, lines: peek.lines, wordLines: peek.lines)
                    .frame(height: peek.cardHeight)
                    .mask { if peek.continuesOnPage { LinearGradient(stops: [.init(color: .black, location: 0.45), .init(color: .black.opacity(0.25), location: 1)], startPoint: .top, endPoint: .bottom) } else { Color.black } }
                    .padding(.top, AgentPeek.gap)
            }
            if peek.hasWarning, case .permission(_, let warning?) = request?.subject {
                AgentWarning(text: warning, size: 11.5).frame(height: AgentPeek.warningHeight).padding(.top, AgentPeek.gap - 2)
            }
            if let question = request?.question {
                Text(question.text).font(.system(size: 13, weight: .medium)).foregroundStyle(LiltStyle.primary).lineLimit(peek.questionLines)
                    .minimumScaleFactor(AgentPeek.smallestQuestion)
                    .frame(height: peek.questionHeight, alignment: .topLeading).padding(.top, 4)
                VStack(spacing: AgentPeek.optionGap) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                        AgentOption(activity: activity.id, action: actions[index], detail: option.detail, isPicked: request?.picked.contains(index) == true, scale: { $0 })
                            .frame(height: AgentPeek.optionHeight)
                    }
                }
                .padding(.top, AgentPeek.gap)
            }
            if peek.continuesOnPage {
                // Not a button of its own: a press anywhere on the pop-up opens the page.
                Label("Read all of it to answer", systemImage: "arrow.down.left.and.arrow.up.right").labelStyle(.titleAndIcon)
                    .font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity).frame(height: AgentPeek.buttonHeight)
                    .background(Capsule().fill(LiltStyle.primary))
                    .padding(.top, AgentPeek.gap)
            }
            if peek.buttons > 0 {
                HStack(spacing: AgentPeek.gap) {
                    ForEach(Array(actions.suffix(peek.buttons).enumerated()), id: \.element.id) { index, action in
                        AgentButton(activity: activity.id, action: action, isMain: index == 0, height: AgentPeek.buttonHeight, size: 12, fills: true)
                    }
                }
                .padding(.top, AgentPeek.gap)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AgentPeek.inset)
        .frame(width: width, height: peek.height, alignment: .top)
        .overlay(alignment: .topLeading) {
            PeekDismissButton(shows: hovered, dismiss: dismiss)
                .frame(width: AgentPeek.inset, height: AgentPeek.titleHeight)
                .padding(.top, AgentPeek.titleTop)
        }
    }
}

// MARK: - Words

enum AgentWords {
    /// The line under the project's name.
    static func status(_ session: AgentSession) -> String {
        switch session.request?.subject {
        case .permission(let call, _): "Wants to \(verb(call))"
        case .plan: "Has a plan for you"
        case .questions(let all, _, let position): all.count > 1 ? "Question \(position + 1) of \(all.count)" : "Has a question"
        case nil: session.headline
        }
    }

    static func peek(_ session: AgentSession) -> String {
        guard let request = session.request else { return session.phase == .calling ? "Needs you" : session.headline }
        let name = session.key.agent.displayName
        return switch request.subject {
        case .permission(let call, _): "\(name) wants to \(verb(call))"
        case .plan: "\(name) has a plan"
        case .questions(let all, _, let position): all.count > 1 ? "\(name) asks, \(position + 1) of \(all.count)" : "\(name) asks"
        }
    }

    private static func verb(_ call: AgentToolCall) -> String {
        switch call.work {
        case .edit: "edit \(call.subject)"
        case .run: "run this"
        case .read: "read \(call.subject)"
        case .search: "search"
        case .browse: "open \(call.subject)"
        case .delegate, .plan, .other: "use \(call.name)"
        }
    }

    static func color(_ phase: AgentPhase) -> Color {
        switch phase {
        case .waiting, .calling: LiltStyle.lowPower
        case .finished: LiltStyle.charging
        case .failed: LiltStyle.warning
        case .ready, .thinking, .working: LiltStyle.secondary
        }
    }

    static func spoken(_ board: AgentBoard) -> String {
        let session = board.front
        return "\(session.key.agent.displayName) on \(session.project), \(status(session))"
    }
}
