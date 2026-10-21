import LiltCore
import SwiftUI

/// The open island: a header row beside the notch, then the page body below it. The header
/// stays in place across page changes so its selection can slide; only the body fades, and the
/// elements a page shares with the wings travel in `MorphLayer` (see Morph.swift).
struct ExpandedView: View {
    let page: ExpandedPage
    let activity: Activity?
    /// A volume or brightness HUD shown while open, in the header in the title's place.
    var hud: HUDState?
    let notch: NotchMetrics
    let send: (IslandEvent) -> Void
    @Environment(\.islandPages) private var pages
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let size = IslandLayout.expandedSize(for: page, activity: activity, notch: notch, openSize: openSize)
        let spacing = OpenSpacing(openSize)
        VStack(spacing: 0) {
            header(width: size.width)
            ZStack(alignment: .top) {
                // The old page leaves quickly and the new one starts fading in while the old is
                // mostly gone, so at most a faint trace of the old page shows under the new one
                // (`MotionSystem.pageSwap`); the shell resizes on its own spring meanwhile.
                pageBody
                    .id(page)
                    .transition(.pageSwap(motion ?? MotionSystem()))
            }
            .padding(.horizontal, spacing.horizontal)
            .padding(.top, spacing.top)
            .padding(.bottom, spacing.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private var pageBody: some View {
        Group {
            if page == .dropZone {
                ShelfExpanded(items: activity.flatMap { if case .shelf(let s) = $0.content { s.items } else { nil } } ?? [], dropping: true)
            } else if let activity {
                switch activity.content {
                case .nowPlaying(let content): NowPlayingExpanded(activity: activity, content: content)
                case .timer(let timer): TimerExpanded(activity: activity, timer: timer)
                case .battery(let battery): BatteryExpanded(activity: activity, battery: battery)
                case .generic(let generic): GenericExpanded(activity: activity, content: generic)
                case .shelf(let shelf): ShelfExpanded(items: shelf.items, dropping: false)
                }
            } else {
                HomeExpanded()
            }
        }
    }

    private func header(width: Double) -> some View {
        let wing = (width - notch.width) / 2
        let titleWidth = max(0, wing - 22)
        let fade = AnyTransition.islandFade(motion ?? MotionSystem())
        return HStack(spacing: 0) {
            // A HUD takes the title's place and gives it back when it ends, cross-fading with it;
            // nothing else moves.
            ZStack(alignment: .leading) {
                if let hud {
                    HeaderHUD(hud: hud, width: titleWidth)
                        .id("hud.\(hud.kind)")
                        .transition(fade)
                } else {
                    // A drive's page renames itself as it ejects; the label is replaced, not cross-faded.
                    InPlaceSwap(key: headerSymbol + "\n" + headerTitle, alignment: .leading) {
                        HStack(spacing: 5) {
                            Image(systemName: headerSymbol).font(.system(size: 10, weight: .semibold))
                            Text(headerTitle).font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(1)
                    .transition(fade)
                }
            }
            .frame(width: titleWidth, alignment: .leading)
            .padding(.leading, 22)
            Spacer(minLength: notch.width)
            Group {
                // Pages stay put during a drag, so the drop zone shows no page buttons.
                if page != .dropZone {
                    PageButtons(pages: pages, current: page, slots: IslandLayout.pageButtonSlots(notch: notch, openSize: openSize)) { send(.selectPage($0)) }
                }
            }
            .frame(width: max(0, wing - IslandLayout.pageButtonEdgeInset), alignment: .trailing)
            .padding(.trailing, IslandLayout.pageButtonEdgeInset)
        }
        .frame(height: notch.height)
    }

    private var headerTitle: String {
        if page == .dropZone { return "Shelf" }
        guard let activity else { return "Lilt" }
        switch activity.content {
        case .shelf: return "Shelf"
        case .nowPlaying: return "Now Playing"
        case .timer(let t): return t.label
        case .battery: return "Battery"
        case .generic(let g): return g.subtitle == nil ? "Activity" : g.title
        }
    }

    private var headerSymbol: String {
        if page == .dropZone { return "tray.and.arrow.down.fill" }
        guard let activity else { return "sparkles" }
        switch activity.content {
        case .shelf: return "tray.full.fill"
        case .nowPlaying: return "waveform"
        case .timer: return "timer"
        case .battery(let b): return b.isCharging ? "bolt.fill" : "battery.75percent"
        case .generic(let g): return g.symbol
        }
    }
}

/// A page as its header button shows it: a symbol, and a title for the tooltip and VoiceOver.
struct PageLabel: Equatable {
    let page: ExpandedPage
    let title: String
    let symbol: String

    init(page: ExpandedPage, activity: Activity?) {
        self.page = page
        switch activity?.content {
        case nil:
            title = "Home"
            symbol = "house.fill"
        case .nowPlaying:
            title = "Now Playing"
            symbol = "music.note"
        case .timer(let timer):
            title = timer.label.isEmpty ? "Timer" : timer.label
            symbol = "timer"
        case .battery(let battery):
            title = "Battery"
            symbol = battery.isCharging ? "bolt.fill" : "battery.75percent"
        case .generic(let generic):
            title = generic.title
            symbol = generic.symbol
        case .shelf:
            title = "Shelf"
            symbol = "tray.full.fill"
        }
    }

    static func labels(for model: IslandModel) -> [PageLabel] {
        model.pages.map { page in
            if case .activity(let id) = page { return PageLabel(page: page, activity: model.activities[id]) }
            return PageLabel(page: page, activity: nil)
        }
    }
}

/// One small button per page in the header's right wing. The current page sits in a capsule
/// that slides between buttons. Pages that do not fit (`IslandLayout.pageButtonSlots`) are
/// listed in an overflow menu on the last button; the host pops it up so the island knows
/// exactly how long it is open.
struct PageButtons: View {
    let pages: [PageLabel]
    let current: ExpandedPage
    let slots: Int
    let select: (ExpandedPage) -> Void
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandActions) private var actions

    private static let width = CGFloat(IslandLayout.pageButtonWidth)
    private static let height: CGFloat = 18

    var body: some View {
        let split = IslandLayout.pageButtonSplit(pageCount: pages.count, slots: slots)
        if split.direct > 0 || split.overflow {
            let direct = Array(pages.prefix(split.direct))
            let rest = Array(pages.dropFirst(split.direct))
            let restSelected = split.overflow && rest.contains { $0.page == current }
            let selected = direct.firstIndex { $0.page == current } ?? (restSelected ? split.direct : nil)
            ZStack(alignment: .leading) {
                if let selected {
                    Capsule()
                        .fill(Color.white.opacity(0.17))
                        .frame(width: Self.width, height: Self.height)
                        .offset(x: CGFloat(selected) * Self.width)
                }
                HStack(spacing: 0) {
                    ForEach(direct, id: \.page) { label in
                        Button { select(label.page) } label: { Image(systemName: label.symbol) }
                            .buttonStyle(PageButtonStyle(width: Self.width, height: Self.height, selected: label.page == current))
                            .help(label.title)
                            .accessibilityLabel(Text(label.title))
                            .accessibilityAddTraits(label.page == current ? .isSelected : [])
                    }
                    if split.overflow {
                        Button { actions?.showPageMenu(rest, current) } label: { Image(systemName: "ellipsis") }
                            .buttonStyle(PageButtonStyle(width: Self.width, height: Self.height, selected: restSelected))
                            .help("More pages")
                            .accessibilityLabel(Text("More pages"))
                    }
                }
            }
            .animation(slide, value: selected)
        }
    }

    private var slide: Animation {
        let spring = (motion ?? MotionSystem()).spring(.shift)
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }
}

/// A page button: dim until hovered or current, with a faint capsule on hover.
private struct PageButtonStyle: ButtonStyle {
    let width: CGFloat
    let height: CGFloat
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, width: width, height: height, selected: selected)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let width: CGFloat
        let height: CGFloat
        let selected: Bool
        @LocalState private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(selected || hovering ? LiltStyle.primary : LiltStyle.secondary)
                .frame(width: width, height: height)
                .background(Capsule().fill(Color.white.opacity(hovering && !selected ? 0.08 : 0)))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A round, quiet control that brightens on hover and dips on press.
struct IslandButtonStyle: ButtonStyle {
    var size: CGFloat = 30
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        StyledIslandButton(configuration: configuration, size: size, prominent: prominent)
    }

    private struct StyledIslandButton: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let prominent: Bool
        @LocalState private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(prominent ? 0.2 : (hovering ? 0.16 : 0.09))))
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
                .contentShape(Circle())
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(LiltStyle.primary)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.22 : 0.11)))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct HomeExpanded: View {
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let spacing = OpenSpacing(openSize)
        HStack(alignment: .center, spacing: 0) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 34, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(LiltStyle.primary)
                    Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            Spacer(minLength: spacing.gap(12))
            VStack(alignment: .trailing, spacing: spacing.gap(8)) {
                Text("Timer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LiltStyle.tertiary)
                HStack(spacing: spacing.gap(6)) {
                    ForEach([5, 10, 25], id: \.self) { minutes in
                        Button("\(minutes)m") { actions?.startTimer(TimeInterval(minutes * 60), "\(minutes) min") }
                            .buttonStyle(PillButtonStyle())
                            .fixedSize()
                    }
                }
            }
            .layoutPriority(1)
        }
    }
}

struct GenericExpanded: View {
    let activity: Activity
    let content: GenericContent
    @Environment(\.islandActions) private var actions
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let spacing = OpenSpacing(openSize)
        VStack(alignment: .leading, spacing: spacing.gap(12)) {
            HStack(spacing: spacing.gap(12)) {
                SharedSlot(activity: activity, role: .symbol, stage: .expanded)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(LiltStyle.accent(content.accent).opacity(0.18)))
                VStack(alignment: .leading, spacing: 2) {
                    // Words that change while the page is open (a drive ejecting) are replaced,
                    // as in the peek, rather than cross-faded on the presentation's spring.
                    InPlaceSwap(key: content.title) {
                        Text(content.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(LiltStyle.primary)
                    }
                    .morphTitle(activity)
                    .lineLimit(1)
                    if let subtitle = content.subtitle {
                        // A built-in source's subtitle can be the system's own explanation (why a
                        // drive did not eject); the action row leaves room for a second line.
                        InPlaceSwap(key: subtitle) {
                            Text(subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                        }
                        .lineLimit(activity.actions.isEmpty ? 1 : 2)
                        .transition(.textReplace(motion ?? MotionSystem()))
                    }
                }
                Spacer(minLength: 8)
                if let target = content.countdownTo {
                    Text(timerInterval: Date()...max(Date(), target), countsDown: true)
                        .font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(LiltStyle.accent(content.accent))
                }
                Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IslandButtonStyle(size: 26))
                    .help("Dismiss")
            }
            if let progress = content.progress {
                ProgressBar(progress: progress, color: accent ?? LiltStyle.accent(content.accent))
                    .frame(height: 5)
            }
            if !activity.actions.isEmpty {
                HStack(spacing: spacing.gap(8)) {
                    ForEach(activity.actions) { action in
                        ActionButton(activityID: activity.id, action: action)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

/// One of an activity's actions as a pill: its symbol and title, tinted red when destructive.
/// The press goes to the source that owns the activity.
struct ActionButton: View {
    let activityID: ActivityID
    let action: ActivityAction
    var compact = false
    @Environment(\.islandActions) private var actions

    var body: some View {
        Button { actions?.performAction(activityID, action.id) } label: {
            HStack(spacing: 5) {
                Image(systemName: action.symbol).font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .accessibilityHidden(true)
                Text(action.title).lineLimit(1)
            }
        }
        .buttonStyle(ActionPillStyle(destructive: action.role == .destructive, compact: compact))
        .fixedSize(horizontal: !compact, vertical: true)
        // Its own button wherever it sits, labelled with the action's title ("Eject", "Join").
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(action.title))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { actions?.performAction(activityID, action.id) }
    }
}

struct ActionPillStyle: ButtonStyle {
    let destructive: Bool
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11 : 12, weight: .semibold, design: .rounded))
            .foregroundStyle(destructive ? LiltStyle.warning : LiltStyle.primary)
            .padding(.horizontal, compact ? 8 : 11)
            .frame(height: compact ? IslandLayout.peekActionSize.height : 26)
            .frame(maxWidth: compact ? .infinity : nil)
            .background(Capsule().fill((destructive ? LiltStyle.warning : Color.white).opacity(configuration.isPressed ? 0.26 : 0.14)))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct ProgressBar: View {
    let progress: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(LiltStyle.track)
                Capsule().fill(color).frame(width: max(proxy.size.height, proxy.size.width * min(1, max(0, progress))))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 1), value: progress)
    }
}

struct TimerExpanded: View {
    let activity: Activity
    let timer: TimerContent
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: OpenSpacing(openSize).gap(16)) {
            SharedSlot(activity: activity, role: .ring, stage: .expanded)
            VStack(alignment: .leading, spacing: 2) {
                SharedSlot(activity: activity, role: .remaining, stage: .expanded)
                InPlaceSwap(key: status) {
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                }
            }
            Spacer(minLength: 8)
            if !timer.isFinished {
                Button { actions?.extendTimer(activity.id, 60) } label: { Text("+1") .font(.system(size: 12, weight: .bold, design: .rounded)) }
                    .buttonStyle(IslandButtonStyle(size: 32))
                    .help("Add a minute")
                Button { actions?.toggleTimer(activity.id) } label: {
                    Image(systemName: timer.pausedRemaining == nil ? "pause.fill" : "play.fill")
                }
                .buttonStyle(IslandButtonStyle(size: 32, prominent: true))
            }
            Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(IslandButtonStyle(size: 32))
                .help("Stop")
        }
    }

    private var status: String {
        timer.isFinished ? "Finished" : (timer.pausedRemaining != nil ? "Paused" : timer.label)
    }
}

struct BatteryExpanded: View {
    let activity: Activity
    let battery: BatteryContent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: OpenSpacing(openSize).gap(16)) {
            SharedSlot(activity: activity, role: .symbol, stage: .expanded)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Int((battery.level * 100).rounded()))%")
                    .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(LiltStyle.primary)
                InPlaceSwap(key: status) {
                    Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                }
            }
            Spacer()
        }
    }

    private var status: String {
        let time = battery.minutesRemaining.map { $0 >= 60 ? "\($0 / 60) h \($0 % 60) min" : "\($0) min" }
        if battery.isCharging { return time.map { "Charging, \($0) until full" } ?? "Charging" }
        if battery.isPluggedIn { return "Plugged in, not charging" }
        let base = battery.isLowPowerMode ? "Low Power Mode" : "On battery"
        return time.map { "\(base), \($0) left" } ?? base
    }
}

private struct IslandPagesKey: EnvironmentKey {
    static let defaultValue: [PageLabel] = []
}

extension EnvironmentValues {
    var islandPages: [PageLabel] {
        get { self[IslandPagesKey.self] }
        set { self[IslandPagesKey.self] = newValue }
    }
}

/// Files kept on the island. Drag one out to use it; hover to remove it. Older files are a
/// page away, behind the chevron on the left.
struct ShelfExpanded: View {
    let items: [ShelfItem]
    let dropping: Bool
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize
    @LocalState private var page = 0

    /// Pages count from the newest files backwards. While dropping, one slot holds the target.
    private var perPage: Int { dropping ? 3 : 4 }

    var body: some View {
        let lastPage = max(0, (items.count - 1) / perPage)
        let shown = min(page, lastPage)
        let end = items.count - shown * perPage
        let start = max(0, end - perPage)
        let spacing = OpenSpacing(openSize)
        VStack(alignment: .leading, spacing: spacing.gap(8)) {
            HStack {
                Text(dropping ? "Drop to keep it here" : "\(items.count) \(items.count == 1 ? "item" : "items") · drag out to use")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
                Spacer()
                if !dropping, !items.isEmpty {
                    Button("Clear") { actions?.clearShelf() }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                }
            }
            HStack(spacing: spacing.gap(8)) {
                if start > 0 {
                    pager("chevron.left", help: "\(start) older") { turn(to: shown + 1) }
                }
                ForEach(items[start..<end]) { item in
                    ShelfItemView(item: item)
                }
                if shown > 0 {
                    pager("chevron.right", help: "Newer") { turn(to: shown - 1) }
                }
                if dropping {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .foregroundStyle(LiltStyle.tertiary)
                        .frame(width: 64, height: 64)
                        .overlay(Image(systemName: "plus").font(.system(size: 16, weight: .semibold)).foregroundStyle(LiltStyle.secondary))
                }
                Spacer(minLength: 0)
            }
        }
        .task {
            // Files can disappear while the shelf is open; a few dozen checks every few seconds
            // cost nothing measurable, and only while the shelf is on screen.
            while !Task.isCancelled {
                actions?.revalidateShelf()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func turn(to newPage: Int) {
        let spring = motion?.spring(.content)
        withAnimation(spring.map { Animation.spring(response: $0.response, dampingFraction: $0.dampingRatio) }) {
            page = newPage
        }
    }

    private func pager(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LiltStyle.secondary)
                .frame(width: 26, height: 64)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(help))
    }
}

/// File icons for shelf tiles, loaded off the main thread and kept for reuse.
@MainActor
final class FileIconCache {
    static let shared = FileIconCache()
    private let cache = NSCache<NSString, NSImage>()

    func cached(_ path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    func icon(for path: String) async -> NSImage {
        if let image = cached(path) { return image }
        let image = await Task.detached(priority: .utility) { NSWorkspace.shared.icon(forFile: path) }.value
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

struct ShelfItemView: View {
    let item: ShelfItem
    @Environment(\.islandActions) private var actions
    @LocalState private var hovering = false
    @LocalState private var icon: NSImage?

    init(item: ShelfItem) {
        self.item = item
        _icon = LocalState(initialValue: FileIconCache.shared.cached(item.path))
    }

    var body: some View {
        VStack(spacing: 3) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(LiltStyle.tertiary)
                        .padding(6)
                }
            }
            .frame(width: 36, height: 36)
            Text(item.name)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 58)
        }
        .frame(width: 64, height: 64)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hovering ? 0.12 : 0.06)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { actions?.removeShelfItem(item.path) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
                .help("Remove from the shelf")
            }
        }
        .onHover { hovering = $0 }
        .task(id: item.path) { icon = await FileIconCache.shared.icon(for: item.path) }
        .onDrag {
            if let provider = NSItemProvider(contentsOf: URL(fileURLWithPath: item.path)) { return provider }
            // The file moved or was deleted since it was shelved.
            actions?.revalidateShelf()
            return NSItemProvider()
        }
        .help(item.path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(item.name))
    }
}
