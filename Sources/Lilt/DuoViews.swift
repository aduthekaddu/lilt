import LiltCore
import SwiftUI

/// Side-by-side split view showing the top two live activities with interactive controls
/// and one-click focus into either full page.
struct DuoExpandedView: View {
    let primary: Activity
    let secondary: Activity
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            DuoPane(activity: primary, send: send)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.trailing, openSize.scale(12))
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(width: 1)
                .padding(.vertical, openSize.scale(6))
                .accessibilityHidden(true)
            DuoPane(activity: secondary, send: send)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, openSize.scale(12))
        }
    }
}

private struct DuoPane: View {
    let activity: Activity
    let send: (IslandEvent) -> Void
    @LocalState private var hoveringHeader = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let label = PageLabel(page: .activity(activity.id), activity: activity)
        VStack(alignment: .leading, spacing: openSize.scale(10)) {
            Button { send(.selectPage(.activity(activity.id))) } label: {
                HStack(spacing: openSize.scale(5)) {
                    Image(systemName: label.symbol)
                        .font(.system(size: openSize.scale(10), weight: .semibold))
                        .accessibilityHidden(true)
                    Text(label.title)
                        .font(.system(size: openSize.scale(11), weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: openSize.scale(4))
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: openSize.scale(8.5), weight: .semibold))
                        .opacity(hoveringHeader ? 0.9 : 0.35)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(hoveringHeader ? LiltStyle.primary : LiltStyle.secondary)
                .padding(.vertical, openSize.scale(3))
                .padding(.horizontal, openSize.scale(6))
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: openSize.scale(6), style: .continuous)
                    .fill(Color.white.opacity(hoveringHeader ? 0.10 : 0)))
            }
            .buttonStyle(.plain)
            // The button reaches past the words, so they start on the same edge as what is below them.
            .padding(.horizontal, openSize.scale(-6))
            .onHover { hoveringHeader = $0 }
            .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hoveringHeader)
            .help("Focus \(label.title)")
            .accessibilityLabel("Focus \(label.title)")

            paneBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var paneBody: some View {
        switch activity.content {
        case .nowPlaying(let content):
            DuoNowPlayingPane(content: content)
        case .timer(let timer):
            DuoTimerPane(activity: activity, timer: timer)
        case .agents(let board):
            DuoAgentsPane(activity: activity, board: board, send: send)
        case .devices:
            // Never half of a pair either.
            EmptyView()
        case .battery(let battery):
            DuoBatteryPane(battery: battery)
        case .generic(let generic):
            DuoGenericPane(activity: activity, content: generic, send: send)
        case .shelf(let shelf):
            DuoShelfPane(shelf: shelf)
        case .files(let work):
            DuoGenericPane(activity: activity, content: GenericContent(title: work.title, subtitle: work.detail, symbol: work.symbol, progress: work.progress), send: send)
                .viewsFileWork(activity.id)
        case .clipboard, .vitals:
            // Never half of a pair (`ActivityStore.duoPair`).
            EmptyView()
        }
    }
}

private struct DuoNowPlayingPane: View {
    let content: NowPlayingContent
    @Environment(\.islandActions) private var actions
    @Environment(\.artwork) private var artwork
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize

    private var tint: Color { accent ?? artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent }
    private var byline: String { content.artist.isEmpty ? content.album : content.artist }

    var body: some View {
        VStack(alignment: .leading, spacing: openSize.scale(10)) {
            HStack(spacing: openSize.scale(10)) {
                CoverArt(radius: openSize.scale(9))
                    .frame(width: openSize.scale(42), height: openSize.scale(42))
                    .shadow(color: tint.opacity(0.28), radius: openSize.scale(6), y: openSize.scale(2))
                VStack(alignment: .leading, spacing: openSize.scale(2)) {
                    Text(content.title)
                        .font(.system(size: openSize.scale(13), weight: .semibold))
                        .foregroundStyle(LiltStyle.primary)
                        .lineLimit(1)
                    if !byline.isEmpty {
                        Text(byline)
                            .font(.system(size: openSize.scale(11), weight: .medium))
                            .foregroundStyle(LiltStyle.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VisualizerBars(isPlaying: content.isPlaying, color: tint, tintEase: .fade(MotionSystem.artworkCrossFade))
                    .frame(width: openSize.scale(16), height: openSize.scale(13))
            }
            HStack(spacing: openSize.scale(14)) {
                Spacer(minLength: 0)
                Button { actions?.media(.previous) } label: { Image(systemName: "backward.fill") }
                    .buttonStyle(IslandButtonStyle(size: 26))
                    .accessibilityLabel("Previous track")
                Button { actions?.media(.togglePlayPause) } label: {
                    Image(systemName: content.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(IslandButtonStyle(size: 32, prominent: true))
                .accessibilityLabel(content.isPlaying ? "Pause" : "Play")
                Button { actions?.media(.next) } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(IslandButtonStyle(size: 26))
                    .accessibilityLabel("Next track")
                Spacer(minLength: 0)
            }
        }
    }
}

private struct DuoTimerPane: View {
    let activity: Activity
    let timer: TimerContent
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let name = PageLabel(page: .activity(activity.id), activity: activity).title
        VStack(alignment: .leading, spacing: openSize.scale(10)) {
            HStack(spacing: openSize.scale(10)) {
                TimerRing(timer: timer, stage: .compact)
                    .frame(width: openSize.scale(34), height: openSize.scale(34))
                VStack(alignment: .leading, spacing: openSize.scale(1)) {
                    TimerText(timer: timer, font: .system(size: openSize.scale(22), weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(LiltStyle.primary)
                    Text(statusText)
                        .font(.system(size: openSize.scale(11), weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: openSize.scale(8)) {
                switch timer.phase {
                case .running:
                    adjusting(name, isRunning: true)
                case .paused:
                    adjusting(name, isRunning: false)
                case .stopped:
                    Button("Undo") { actions?.undoTimer() }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityLabel("Undo stopping \(name)")
                case .finished:
                    EmptyView()
                }
                Spacer(minLength: 0)
                Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IslandButtonStyle(size: 28))
                    .accessibilityLabel(timer.isFinished ? "Dismiss \(name)" : "Stop \(name)")
                    .opacity(timer.isStopped ? 0.4 : 1)
            }
        }
    }

    @ViewBuilder private func adjusting(_ name: String, isRunning: Bool) -> some View {
        Button { actions?.extendTimer(activity.id, 60) } label: {
            Text("+1").font(.system(size: openSize.scale(11), weight: .bold, design: .rounded))
        }
        .buttonStyle(IslandButtonStyle(size: 28))
        .accessibilityLabel("Add a minute to \(name)")
        Button { actions?.toggleTimer(activity.id) } label: { Image(systemName: isRunning ? "pause.fill" : "play.fill") }
            .buttonStyle(IslandButtonStyle(size: 28, prominent: true))
            .accessibilityLabel(isRunning ? "Pause \(name)" : "Resume \(name)")
    }

    private var statusText: String {
        switch timer.phase {
        case .running: "Running"
        case .paused: "Paused"
        case .finished: "Finished"
        case .stopped: "Stopped"
        }
    }
}

private struct DuoAgentsPane: View {
    let activity: Activity
    let board: AgentBoard
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let session = board.front
        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            HStack(spacing: openSize.scale(10)) {
                AgentPip(session: session, size: openSize.scale(34), isTiny: false)
                VStack(alignment: .leading, spacing: openSize.scale(2)) {
                    Text(session.project.isEmpty ? session.key.agent.displayName : session.project)
                        .font(.system(size: openSize.scale(13), weight: .semibold))
                        .foregroundStyle(LiltStyle.primary)
                        .lineLimit(1)
                    Text(session.request == nil && session.headline.isEmpty ? session.phase.statusWord : AgentWords.status(session))
                        .font(.system(size: openSize.scale(11), weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            DuoActions(activity: activity, send: send)
        }
    }
}

/// The buttons of half a page. What asks something is cut there, so its button leads to its page, which shows all of it.
private struct DuoActions: View {
    let activity: Activity
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        if activity.asksSomething {
            Button { send(.selectPage(.activity(activity.id))) } label: {
                Label("Open to answer", systemImage: "arrow.up.left.and.arrow.down.right").lineLimit(1)
            }
            .buttonStyle(ActionPillStyle(destructive: false, compact: true))
        } else if !activity.halfPageActions.isEmpty {
            HStack(spacing: openSize.scale(6)) {
                ForEach(activity.halfPageActions) { ActionButton(activityID: activity.id, action: $0, compact: true) }
            }
        }
    }
}

private struct DuoBatteryPane: View {
    let battery: BatteryContent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(12)) {
            BatteryGlyph(battery: battery)
                .scaleEffect(openSize.scale(1.35))
                .frame(width: openSize.scale(36), height: openSize.scale(22))
            VStack(alignment: .leading, spacing: openSize.scale(2)) {
                Text("\(Int((battery.level * 100).rounded()))%")
                    .font(.system(size: openSize.scale(24), weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(LiltStyle.primary)
                Text(status)
                    .font(.system(size: openSize.scale(11), weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, openSize.scale(8))
    }

    private var status: String {
        let time = battery.minutesRemaining.map { $0 >= 60 ? "\($0 / 60) h \($0 % 60) min" : "\($0) min" }
        if battery.isCharging { return time.map { "Charging, \($0)" } ?? "Charging" }
        if battery.isPluggedIn { return "Plugged in" }
        let base = battery.isLowPowerMode ? "Low Power" : "On battery"
        return time.map { "\(base), \($0)" } ?? base
    }
}

private struct DuoGenericPane: View {
    let activity: Activity
    let content: GenericContent
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            HStack(spacing: openSize.scale(9)) {
                Image(systemName: content.symbol)
                    .font(.system(size: openSize.scale(14), weight: .semibold))
                    .foregroundStyle(LiltStyle.accent(content.accent))
                    .frame(width: openSize.scale(30), height: openSize.scale(30))
                    .background(RoundedRectangle(cornerRadius: openSize.scale(8), style: .continuous)
                        .fill(LiltStyle.accent(content.accent).opacity(0.18)))
                VStack(alignment: .leading, spacing: openSize.scale(1)) {
                    Text(content.title)
                        .font(.system(size: openSize.scale(13), weight: .semibold))
                        .foregroundStyle(LiltStyle.primary)
                        .lineLimit(1)
                    if let subtitle = content.subtitle {
                        Text(subtitle)
                            .font(.system(size: openSize.scale(11), weight: .medium))
                            .foregroundStyle(LiltStyle.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let target = content.countdownTo {
                    Text(timerInterval: .countdown(to: target), countsDown: true)
                        .font(.system(size: openSize.scale(14), weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(LiltStyle.accent(content.accent))
                } else {
                    Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(IslandButtonStyle(size: 24))
                        .accessibilityLabel("Dismiss \(content.title)")
                }
            }
            if let progress = content.progress {
                ProgressBar(progress: progress, color: accent ?? LiltStyle.accent(content.accent))
                    .frame(height: openSize.scale(4.5))
            }
            DuoActions(activity: activity, send: send)
        }
    }
}

private struct DuoShelfPane: View {
    let shelf: ShelfContent
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(alignment: .leading, spacing: openSize.scale(6)) {
            if shelf.items.isEmpty {
                Text("Drop files to hold them here")
                    .font(.system(size: openSize.scale(12), weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
                    .padding(.top, openSize.scale(8))
            } else {
                ForEach(shelf.items.prefix(3)) { item in
                    Button {
                        if item.isAvailable { actions?.openShelfItem(item) }
                    } label: {
                        HStack(spacing: openSize.scale(6)) {
                            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                                .font(.system(size: openSize.scale(10), weight: .semibold))
                                .foregroundStyle(LiltStyle.secondary)
                                .accessibilityHidden(true)
                            Text(item.name)
                                .font(.system(size: openSize.scale(11.5), weight: .medium))
                                .foregroundStyle(LiltStyle.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, openSize.scale(7))
                        .padding(.vertical, openSize.scale(4))
                        .background(RoundedRectangle(cornerRadius: openSize.scale(6), style: .continuous)
                            .fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .opacity(item.isAvailable ? 1 : 0.45)
                    .accessibilityLabel("Open \(item.name)")
                }
            }
        }
    }
}

private extension AgentPhase {
    var statusWord: String {
        switch self {
        case .ready: "Ready"
        case .thinking: "Thinking"
        case .working: "Working"
        case .waiting: "Needs approval"
        case .calling: "Waiting for answer"
        case .finished: "Done"
        case .failed: "Failed"
        }
    }
}
