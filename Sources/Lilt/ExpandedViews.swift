import Foundation
import LiltCore
import LiltletKit
import QuickLookThumbnailing
import SwiftUI

/// The open island: a header row beside the notch, then the page body below it. The header
/// stays in place across page changes so its selection can slide; only the body fades, or slides
/// with the fingers, and the elements a page shares with the wings travel in `MorphLayer` (see Morph.swift).
struct ExpandedView: View {
    let page: ExpandedPage
    let activity: Activity?
    /// Secondary activity when `page` is `.duo`.
    var secondary: Activity? = nil
    /// Whether the header offers the Duo split toggle button.
    var canShowDuo = false
    /// Nil while the page is at rest.
    var slide: PageSlide?
    /// A volume or brightness HUD shown while open, in the header in the title's place.
    var hud: HUDState?
    var alert: Activity?
    let notch: NotchMetrics
    let send: (IslandEvent) -> Void
    @Environment(\.islandPages) private var pages
    @Environment(\.islandActions) private var actions
    @Environment(\.displayScale) private var displayScale
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandPinned) private var isPinned
    @LocalState private var isLabelHovered = false

    var body: some View {
        let size = IslandLayout.expandedSize(for: page, activity: activity, notch: notch, openSize: openSize)
        let layout = IslandLayout(notch: notch, openSize: openSize)
        let shape = slide.map { layout.geometry(for: .expanded(page: page, activity: activity, secondary: secondary), sliding: $0) }
        let front = PageSlide.Page(page: page, activity: activity, secondary: secondary, place: 0)
        VStack(spacing: 0) {
            // It belongs to the island rather than to a page, so it keeps to the outline.
            header(width: shape?.width ?? size.width, inset: openSize.scale(IslandLayout.pageInset))
            ZStack(alignment: .top) {
                ForEach([front] + (slide?.beside ?? []), id: \.page) { shown in
                    // Each page is laid out once, at its own size, wherever it is.
                    let x = (Double(shown.place) + (slide?.offset ?? 0)) * IslandLayout.pageDistance(notch: notch, openSize: openSize)
                    pageBody(shown)
                        // Every frame of a slide says where the page is; nothing in between is SwiftUI's to add.
                        // Whole pixels, as symbols keep to them and words do not: apart, they would shiver.
                        .animation(nil) { $0.offset(x: (x * displayScale).rounded() / displayScale) }
                        // The old page leaves quickly and the new one starts fading in while the old is
                        // mostly gone, so at most a faint trace of the old page shows under the new one
                        // (`MotionSystem.pageSwap`); the shell resizes on its own spring meanwhile. A
                        // page beside the front one comes and goes out of sight.
                        .transition(slide == nil ? .pageSwap(motion ?? MotionSystem()) : .identity)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private func pageBody(_ shown: PageSlide.Page) -> some View {
        let shownPage = shown.page, shownActivity = shown.activity
        let size = IslandLayout.expandedSize(for: shownPage, activity: shownActivity, notch: notch, openSize: openSize)
        let inset = openSize.scale(IslandLayout.pageInset)
        let width = size.width - 2 * inset
        // Its words or blocks come and go below. What is above them must not move with the growing page.
        let hangsFromTop = switch shownActivity?.content {
        case .nowPlaying?, .liltlet?: true
        default: false
        }
        return Group {
            if case .duo = shownPage, let primary = shownActivity, let second = shown.secondary {
                DuoExpandedView(primary: primary, secondary: second, send: send)
            } else if shownPage == .dropZone {
                ShelfExpanded(shelf: shownActivity.flatMap { if case .shelf(let s) = $0.content { s } else { nil } } ?? ShelfContent(items: []),
                              dropping: true, width: width, send: send)
            } else if let shownActivity {
                switch shownActivity.content {
                case .nowPlaying(let content): NowPlayingExpanded(activity: shownActivity, content: content)
                case .timer(let timer): TimerExpanded(activity: shownActivity, timer: timer, send: send)
                case .battery(let battery): BatteryExpanded(activity: shownActivity, battery: battery)
                case .generic(let generic): GenericExpanded(activity: shownActivity, content: generic)
                case .agents(let board): AgentExpanded(activity: shownActivity, board: board, send: send)
                case .shelf(let shelf): ShelfExpanded(shelf: shelf, dropping: false, width: width, send: send)
                case .clipboard(let clip): ClipboardExpanded(content: clip, width: width, send: send)
                case .files(let work): FileWorkExpanded(activity: shownActivity, work: work, send: send)
                case .vitals: VitalsExpanded()
                case .liltlet(let page): LiltletExpanded(activity: shownActivity, page: page, send: send)
                }
            } else if shownPage == .line, let line = actions?.line {
                QuickLineExpanded(line: line, width: width, send: send)
            } else {
                HomeExpanded(width: width, send: send)
            }
        }
        // Lines of text are not exactly as much taller as their letters are larger. The
        // difference goes to the top, and the space under every page is the same.
        .frame(height: openSize.scale(IslandLayout.bodyHeight(for: shownPage, activity: shownActivity)), alignment: hangsFromTop ? .top : .bottom)
        .padding(.horizontal, inset)
        .padding(.top, openSize.scale(IslandLayout.pageTop))
        .frame(width: size.width, height: max(0, size.height - notch.height), alignment: .top)
    }

    /// Shrink a hair before truncating, so a title a point or two over the room still shows whole.
    private static let headerMinimumScale: CGFloat = 0.9

    /// The label starts where the page body does.
    private func header(width: Double, inset: Double) -> some View {
        let wing = (width - notch.width) / 2
        // The page is named as its page button names it (`PageLabel`), on every page.
        let label = PageLabel(page: page, activity: activity), isLiltlet = label.kind == .part(.liltlets)
        // Pages stay put during a drag, so the drop zone shows no page buttons.
        let buttonCount = page == .dropZone ? 0 : pages.count
        let row = IslandLayout.pageButtonRow(pageWidth: width, pageCount: buttonCount, notch: notch, openSize: openSize)
        let isDuo: Bool = if case .duo = page { true } else { false }
        let showDuoButton = page != .dropZone && canShowDuo
        let duoButtonWidth = openSize.scale(IslandLayout.pageButtonWidth)
        let duoButtonHeight = openSize.scale(18)
        let trailingRoom = width - row.upperBound
        let duoFitsTrailing = trailingRoom >= duoButtonWidth + openSize.scale(8)
        let rawLabelWidth = IslandLayout.headerLabelWidth(pageWidth: width, pageCount: buttonCount, notch: notch,
                                                          openSize: openSize, inset: inset)
        let labelWidth = showDuoButton && !duoFitsTrailing ? max(0, rawLabelWidth - duoButtonWidth - openSize.scale(4)) : rawLabelWidth
        let fade = AnyTransition.islandFade(motion ?? MotionSystem())
        return ZStack(alignment: .leading) {
            // A HUD takes the title's place and gives it back when it ends, cross-fading with it;
            // nothing else moves. The HUD keeps to the wing beside the notch.
            ZStack(alignment: .leading) {
                if let hud {
                    HeaderHUD(hud: hud, width: max(0, wing - inset))
                        .id("hud.\(hud.kind)")
                        .transition(fade)
                } else if let alert {
                    let title = PeekDetail.lines(for: alert).0
                    Text(title)
                        .font(.system(size: openSize.scale(11), weight: .semibold))
                        .foregroundStyle(LiltStyle.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .frame(width: labelWidth, height: notch.height, alignment: .leading)
                        .accessibilityLabel(Text(title))
                        .id(alert.id)
                        .transition(fade)
                } else {
                    // A drive's page renames itself as it ejects; the label is replaced, not cross-faded.
                    InPlaceSwap(key: label.symbol + "\n" + label.title, alignment: .leading) {
                        HStack(spacing: openSize.scale(5)) {
                            PageSymbolPin(symbol: label.symbol, canPin: page != .dropZone, isPinned: isPinned, isLabelHovered: isLabelHovered) { send(.togglePin) }
                            PageName(title: label.title, isLiltlet: isLiltlet, marksLiltlet: isLiltlet && label.symbol != LiltletManifest.defaultSymbol, minimumScale: Self.headerMinimumScale)
                        }
                    }
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(1)
                    .frame(width: labelWidth, height: notch.height, alignment: .leading)
                    .onHover { isLabelHovered = $0 }
                    .transition(fade)
                }
            }
            .padding(.leading, inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if page != .dropZone {
                    PageButtons(pages: pages, current: page == .line ? .home : page, slots: IslandLayout.pageButtonSlots(notch: notch, openSize: openSize), slide: slide) {
                        send(.selectPage($0))
                    }
                }
            }
            .padding(.leading, row.lowerBound)
            if showDuoButton {
                let duoX = duoFitsTrailing
                    ? width - openSize.scale(IslandLayout.pageButtonEdgeInset) - duoButtonWidth
                    : inset + labelWidth + openSize.scale(4)
                Button { send(.toggleDuo) } label: { Image(systemName: "rectangle.split.2x1") }
                    .buttonStyle(PageButtonStyle(width: duoButtonWidth, height: duoButtonHeight, selected: isDuo))
                    .background(Capsule().fill(Color.white.opacity(isDuo ? 0.17 : 0)))
                    .help(isDuo ? "Exit Duo view (⌘D)" : "Duo split view (⌘D)")
                    .accessibilityLabel(Text(isDuo ? "Exit Duo view" : "Duo split view"))
                    .accessibilityAddTraits(isDuo ? .isSelected : [])
                    .padding(.leading, duoX)
            }
        }
        .frame(width: width, height: notch.height)
    }
}

/// The page's name. A Liltlet's has a puzzle piece after it where there is room: whatever such a page asks for, it is not Lilt that asks.
private struct PageName: View {
    let title: String
    let isLiltlet: Bool
    let marksLiltlet: Bool
    let minimumScale: CGFloat
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if marksLiltlet {
                HStack(spacing: openSize.scale(5)) {
                    name.fixedSize()
                    Image(systemName: LiltletManifest.defaultSymbol).font(.system(size: openSize.scale(8), weight: .semibold)).foregroundStyle(LiltStyle.tertiary)
                        .help("A Liltlet")
                        .accessibilityHidden(true)
                }
            }
            name.minimumScaleFactor(minimumScale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var name: some View {
        Text(title)
            .font(.system(size: openSize.scale(11), weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .allowsTightening(true)
            // The full page name, including the part an ellipsis hides.
            .accessibilityLabel(Text(isLiltlet ? "\(title), a Liltlet" : title))
    }
}

/// The page's symbol in front of its name, which is also the pin. It turns into one while the pointer is
/// on the name or the island is pinned, so nothing more stands in the header.
private struct PageSymbolPin: View {
    let symbol: String
    let canPin: Bool
    let isPinned: Bool
    let isLabelHovered: Bool
    let toggle: () -> Void
    @LocalState private var isHovering = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent

    var body: some View {
        let showsPin = canPin && (isPinned || isLabelHovered || isHovering)
        let reach = openSize.scale(6)
        Button(action: toggle) {
            ZStack {
                Image(systemName: symbol).opacity(showsPin ? 0 : 1).scaleEffect(showsPin ? 0.6 : 1)
                Image(systemName: isPinned ? "pin.fill" : "pin").opacity(showsPin ? 1 : 0).scaleEffect(showsPin ? 1 : 0.6)
                    .foregroundStyle(isPinned ? accent ?? LiltStyle.defaultAccent : isHovering ? LiltStyle.primary : LiltStyle.secondary)
            }
            .font(.system(size: openSize.scale(10), weight: .semibold))
            // Easier to hit than the symbol is large, and no wider in the row.
            .padding(reach)
            .background(Circle().fill(Color.white.opacity(isHovering && canPin ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-reach)
        .disabled(!canPin)
        .jumpsWithReduceMotion()
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration * 1.5), value: showsPin)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isHovering)
        .onHover { isHovering = $0 }
        .help(isPinned ? "Let the island close by itself (⌘P)" : "Keep the island open (⌘P)")
        .accessibilityLabel(Text(isPinned ? "Unpin island" : "Keep island open"))
        .accessibilityAddTraits(isPinned ? .isSelected : [])
        .accessibilityHidden(!canPin)
    }
}

/// One small button per page in the header's right wing. The current page sits in a capsule
/// that slides between buttons (and tracks two-finger `PageSwipe` live), or jumps with Reduce Motion.
/// Pages that do not fit (`IslandLayout.pageButtonSlots`) are listed in an overflow menu on the last
/// button; the host pops it up so the island knows exactly how long it is open.
struct PageButtons: View {
    let pages: [PageLabel]
    let current: ExpandedPage
    let slots: Int
    var slide: PageSlide? = nil
    let select: (ExpandedPage) -> Void
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @LocalState private var hold = Hold.none
    /// Goes back to false also when the system takes the pointer away in the middle.
    @GestureState private var isHolding = false

    private enum Hold {
        case none
        case loose(ExpandedPage, RowDrag, among: Set<ExpandedPage>)
        /// A page came or went under the hand, so the places it was dragged between are others now. The rest of the drag does nothing.
        case over
    }

    private var held: (page: ExpandedPage, drag: RowDrag)? { if case .loose(let page, let drag, _) = hold { (page, drag) } else { nil } }

    private static let space = "pageButtons"
    private var width: CGFloat { openSize.scale(IslandLayout.pageButtonWidth) }
    private var height: CGFloat { openSize.scale(18) }

    var body: some View {
        let split = IslandLayout.pageButtonSplit(pageCount: pages.count, slots: slots)
        if split.direct > 0 || split.overflow {
            let direct = Array(pages.prefix(split.direct))
            let rest = Array(pages.dropFirst(split.direct))
            let restSelected = split.overflow && rest.contains { $0.page == current }
            let reduce = motion?.reduceMotion == true
            let slot = PageIndicatorTrack.slotPosition(
                pages: pages.map(\.page),
                current: current,
                direct: split.direct,
                overflow: split.overflow,
                slide: slide,
                reduceMotion: reduce
            )
            ZStack(alignment: .leading) {
                if let slot {
                    Capsule()
                        .fill(Color.white.opacity(0.17))
                        .frame(width: width, height: height)
                        .offset(x: place(of: current, at: slot, among: direct))
                        .transaction { if held?.page == current { $0.animation = nil } }
                }
                ForEach(Array(direct.enumerated()), id: \.element.page) { index, label in button(label, at: index, among: direct) }
                if split.overflow {
                    Button { actions?.showPageMenu(rest, current) } label: { Image(systemName: "ellipsis") }
                        .buttonStyle(PageButtonStyle(width: width, height: height, selected: restSelected))
                        .help("More pages")
                        .accessibilityLabel(Text("More pages"))
                        .offset(x: Double(split.direct) * width)
                }
            }
            .frame(width: Double(split.direct + (split.overflow ? 1 : 0)) * width, alignment: .leading)
            .coordinateSpace(.named(Self.space))
            .jumpsWithReduceMotion()
            .animation(slide == nil ? slideAnimation : nil, value: slot)
            // The others glide out of the way of the held one, which turns this off for itself.
            .animation(slideAnimation, value: held?.drag.slot)
            .onChange(of: isHolding) { if !isHolding { letGo() } }
            .onDisappear { hold = .none }
            .onChange(of: Set(direct.map(\.page))) { if held != nil { withAnimation(slideAnimation) { hold = .over } } }
        }
    }

    // MARK: - Moving a page

    /// A button that is held for a moment comes loose and goes where the pointer takes it. The others make room.
    private func button(_ label: PageLabel, at index: Int, among direct: [PageLabel]) -> some View {
        let isHeld = held?.page == label.page
        return Button { select(label.page) } label: { Image(systemName: label.symbol) }
            .buttonStyle(PagePressStyle(look: PageButtonStyle(width: width, height: height, selected: label.page == current), isLoose: isHeld))
            .help(label.title)
            .accessibilityLabel(Text(label.title))
            .accessibilityAddTraits(label.page == current ? .isSelected : [])
            .accessibilityActions {
                // Past the next page of another part, as those of one part stay together.
                if let kind = label.kind {
                    if let left = direct[..<index].lastIndex(where: { $0.kind != nil && $0.kind != kind }) { Button("Move Left") { move(label, from: index, to: left, among: direct) } }
                    if let right = direct[index...].firstIndex(where: { $0.kind != nil && $0.kind != kind }) { Button("Move Right") { move(label, from: index, to: right, among: direct) } }
                }
            }
            .simultaneousGesture(holding(label, at: index, among: direct), including: canMove(label, among: direct) ? .all : .subviews)
            .offset(x: place(of: label.page, at: Double(index), among: direct))
            .transaction { if isHeld { $0.animation = nil } }
            .zIndex(isHeld ? 1 : 0)
    }

    /// Not without a page of another part to go past.
    private func canMove(_ label: PageLabel, among direct: [PageLabel]) -> Bool {
        label.kind != nil && direct.contains { $0.kind != nil && $0.kind != label.kind }
    }

    /// While one is held the others leave it its place, also where it will not stay: a timer among the other timers.
    private func place(of page: ExpandedPage, at slot: Double, among direct: [PageLabel]) -> Double {
        guard let held else { return slot * width }
        if held.page == page { return held.drag.offset }
        guard let row = Int(exactly: slot), let index = direct.firstIndex(where: { $0.page == held.page }) else { return slot * width }
        return Double(held.drag.place(of: row, held: index)) * width
    }

    private func holding(_ label: PageLabel, at index: Int, among direct: [PageLabel]) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25, maximumDistance: 5)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .updating($isHolding) { value, isHolding, _ in if case .second(true, _) = value { isHolding = true } }
            .onChanged { value in
                guard case .second(true, let pointer) = value else { return }
                let row = Set(direct.map(\.page))
                if case .over = hold { return }
                if case .loose(_, _, let among) = hold, among != row { return }
                var drag = held?.page == label.page ? held!.drag : RowDrag(row: index, of: direct.count, rowHeight: width)
                if held == nil { actions?.tick() }
                let slot = drag.slot
                drag.move(by: Double(pointer?.translation.width ?? 0))
                var change = Transaction()
                change.tracksVelocity = true
                withTransaction(change) { hold = .loose(label.page, drag, among: row) }
                if drag.slot != slot, let from = direct.firstIndex(where: { $0.page == label.page }) {
                    actions?.tick()
                    move(label, from: from, to: drag.slot, among: direct)
                }
            }
            .onEnded { _ in letGo() }
    }

    private func letGo() {
        if case .none = hold { return }
        withAnimation(slideAnimation) { hold = .none }
    }

    /// Pages of one part, such as several timers, move together.
    private func move(_ label: PageLabel, from index: Int, to target: Int, among direct: [PageLabel]) {
        guard let kind = label.kind, direct.indices.contains(index), direct.indices.contains(target),
              direct[index].page == label.page else { return }
        var moved = direct
        moved.insert(moved.remove(at: index), at: target)
        let other = moved.prefix(target).last { $0.kind != nil && $0.kind != kind }?.kind
        actions?.movePage(kind, other, pages.compactMap(\.kind))
    }

    private var slideAnimation: Animation {
        let spring = (motion ?? MotionSystem()).spring(.shift)
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }
}

/// How every button of the island takes a press: it dips. With Reduce Motion it dims where it is.
struct PressDip: ViewModifier {
    let isPressed: Bool
    let scale: CGFloat
    @Environment(\.islandMotion) private var motion

    func body(content: Content) -> some View {
        let system = motion ?? MotionSystem()
        let reduce = system.reduceMotion
        let micro = system.spring(.micro)
        content
            .scaleEffect(isPressed && !reduce ? scale : 1)
            .opacity(isPressed && reduce ? 0.5 : 1)
            .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: isPressed)
    }
}

/// A page button: dim until hovered or current, with a faint capsule on hover.
private struct PageButtonStyle: ButtonStyle {
    let width: CGFloat
    let height: CGFloat
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        look(configuration.label, isPressed: configuration.isPressed)
    }

    func look<Label: View>(_ label: Label, isPressed: Bool) -> some View {
        Styled(label: label, isPressed: isPressed, width: width, height: height, selected: selected)
    }

    private struct Styled<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let width: CGFloat
        let height: CGFloat
        let selected: Bool
        @LocalState private var hovering = false
        @Environment(\.islandOpenSize) private var openSize
        @Environment(\.islandMotion) private var motion

        var body: some View {
            label
                .font(.system(size: openSize.scale(10), weight: .semibold))
                .foregroundStyle(selected || hovering ? LiltStyle.primary : LiltStyle.secondary)
                .frame(width: width, height: height)
                .background(Capsule().fill(Color.white.opacity(hovering && !selected ? 0.08 : 0)))
                .contentShape(Capsule())
                .modifier(PressDip(isPressed: isPressed, scale: 0.88))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A page button that changes the page as the mouse button goes down, as tabs do, and once however long
/// it is held and wherever it comes up.
private struct PagePressStyle: PrimitiveButtonStyle {
    let look: PageButtonStyle
    /// Held long enough to be moved.
    let isLoose: Bool

    func makeBody(configuration: Configuration) -> some View {
        Pressed(configuration: configuration, look: look, isLoose: isLoose)
    }

    private struct Pressed: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let look: PageButtonStyle
        let isLoose: Bool
        @LocalState private var isPressed = false
        @Environment(\.islandMotion) private var motion

        var body: some View {
            let micro = (motion ?? MotionSystem()).spring(.micro)
            // Only the press's start and end matter, so it never becomes a long one. With Reduce Motion a loose one stays
            // dimmed, as it does not grow.
            look.look(configuration.label, isPressed: isPressed && (!isLoose || motion?.reduceMotion == true))
                .scaleEffect(isLoose && motion?.reduceMotion != true ? 1.3 : 1)
                .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: isLoose)
                .onLongPressGesture(minimumDuration: .infinity, maximumDistance: .infinity) {} onPressingChanged: { pressing in
                    isPressed = pressing
                    if pressing { configuration.trigger() }
                }
        }
    }
}

/// A round, quiet control that brightens on hover and dips on press. `size` is the one at Standard.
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
        @Environment(\.islandOpenSize) private var openSize
        @Environment(\.islandMotion) private var motion

        var body: some View {
            let size = openSize.scale(size)
            configuration.label
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(prominent ? (hovering ? 0.26 : 0.20) : (hovering ? 0.17 : 0.09))))
                .overlay(Circle().strokeBorder(Color.white.opacity(hovering ? 0.16 : (prominent ? 0.10 : 0)), lineWidth: 0.75))
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.88))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
                .contentShape(Circle())
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    var tint: Color? = nil
    /// As wide as it is tall, for a symbol alone.
    var isRound = false

    func makeBody(configuration: Configuration) -> some View {
        StyledPillButton(configuration: configuration, tint: tint, isRound: isRound)
    }

    private struct StyledPillButton: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color?
        let isRound: Bool
        @LocalState private var hovering = false
        @Environment(\.islandOpenSize) private var openSize
        @Environment(\.islandMotion) private var motion

        var body: some View {
            let base = tint ?? Color.white
            let fillOpacity = configuration.isPressed ? 0.26 : (hovering ? 0.19 : (tint != nil ? 0.22 : 0.11))
            configuration.label
                .font(.system(size: openSize.scale(12), weight: .semibold, design: .rounded))
                .foregroundStyle(tint ?? LiltStyle.primary)
                .padding(.horizontal, isRound ? 0 : openSize.scale(11))
                .frame(width: isRound ? openSize.scale(26) : nil, height: openSize.scale(26))
                .background(Capsule().fill(base.opacity(fillOpacity)))
                .overlay(Capsule().strokeBorder(base.opacity(hovering || tint != nil ? 0.22 : 0), lineWidth: 0.75))
                .contentShape(Capsule())
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.94))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

struct HomeExpanded: View {
    let width: Double
    let send: (IslandEvent) -> Void
    @Environment(\.agenda) private var agenda
    @Environment(\.homeTools) private var tools
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.companion) private var companion

    var body: some View {
        // Without tools the greeting has the page to itself, as tall as with them.
        let pip = openSize.scale(tools.isEmpty ? 64 : 50)
        VStack(alignment: .leading, spacing: openSize.scale(10)) {
            HStack(alignment: .center, spacing: 0) {
                if let companion {
                    Button { companion.poke() } label: {
                        PipView(mood: companion.mood, tint: companion.skin.primaryColor, gaze: companion.gaze, size: pip, blinks: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, openSize.scale(12))
                }
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: openSize.scale(2)) {
                        let words = HomeWords.line(mood: companion?.mood ?? .calm, at: context.date)
                        InPlaceSwap(key: words, alignment: .leading) {
                            Text(words).font(.system(size: openSize.scale(19), weight: .semibold, design: .rounded)).foregroundStyle(LiltStyle.primary)
                        }
                        Group {
                            if let event = UpcomingEvents.next(in: agenda, after: context.date), let start = event.start {
                                HStack(spacing: openSize.scale(5)) {
                                    Capsule().fill(event.color.map { LiltStyle.accent($0) } ?? LiltStyle.secondary).frame(width: openSize.scale(3), height: openSize.scale(12))
                                        .accessibilityHidden(true)
                                    Text(start, format: .dateTime.hour().minute()).monospacedDigit().layoutPriority(1)
                                    Text(event.title)
                                }
                                .accessibilityElement(children: .combine)
                            } else {
                                Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                            }
                        }
                        .font(.system(size: openSize.scale(12), weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                Spacer(minLength: openSize.scale(8))
                QuickLineOpener(send: send)
            }
            .frame(height: openSize.scale(tools.isEmpty ? 86 : 50))

            if !tools.isEmpty { HomeToolRow(tools: tools, width: width, send: send) }
        }
        .onContinuousHover { phase in
            guard let companion else { return }
            switch phase {
            case .active(let point):
                companion.setGaze(CompanionGaze.looking(dx: point.x - openSize.scale(21), dy: point.y - openSize.scale(28), radius: openSize.scale(110)))
            case .ended:
                companion.pointerLeft()
            }
        }
    }
}

/// The capsule a custom timer is typed into. What is no length stays there to be corrected, and says so.
struct CustomTimerInputField: View {
    /// At Standard.
    static let width: CGFloat = 172

    let start: (TimeInterval, String) -> Void
    let close: () -> Void
    @LocalState private var refusals = 0
    @LocalState private var isRefused = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let tint = isRefused ? LiltStyle.warning : .white
        CustomTimerField(submit: submit, typed: { isRefused = false }, close: close)
            .frame(height: openSize.scale(16))
            .padding(.horizontal, openSize.scale(11))
            .frame(width: openSize.scale(Self.width), height: openSize.scale(26))
            .background(Capsule().fill(tint.opacity(isRefused ? 0.18 : 0.14)))
            .overlay(Capsule().strokeBorder(tint.opacity(isRefused ? 0.8 : 0.22), lineWidth: 0.75))
            .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isRefused)
            .keyframeAnimator(initialValue: 0.0, trigger: motion?.reduceMotion == true ? 0 : refusals) { field, shift in
                field.offset(x: openSize.scale(shift))
            } keyframes: { _ in
                CubicKeyframe(-5, duration: 0.06)
                CubicKeyframe(4, duration: 0.09)
                CubicKeyframe(-2, duration: 0.09)
                CubicKeyframe(0, duration: 0.09)
            }
    }

    /// Whether the field is done with what was typed. Nothing typed is a way out, not a mistake.
    private func submit(_ typed: String) -> Bool {
        if typed.allSatisfy(\.isWhitespace) { return true }
        guard let timer = CustomTimerInput.parse(typed) else {
            isRefused = true
            refusals += 1
            return false
        }
        start(timer.duration, timer.label)
        return true
    }
}

/// Non-activating single-line input for custom timer shorthand ("15m tea", "45m", "1h30m").
private struct CustomTimerField: NSViewRepresentable {
    let submit: (String) -> Bool
    let typed: () -> Void
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FocusField {
        let field = FocusField()
        field.placeholderString = "15m tea…"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: context.environment.islandOpenSize.scale(12), weight: .medium)
        field.textColor = NSColor(LiltStyle.primary)
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Custom timer duration")
        return field
    }

    func updateNSView(_ field: FocusField, context: Context) { context.coordinator.view = self }

    static func dismantleNSView(_ field: FocusField, coordinator: Coordinator) {
        coordinator.finish()
    }

    final class FocusField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var view: CustomTimerField
        private var isFinished = false

        init(_ view: CustomTimerField) { self.view = view }

        func finish() {
            guard !isFinished else { return }
            isFinished = true
            view.close()
        }

        func controlTextDidChange(_ obj: Notification) { view.typed() }

        func controlTextDidEndEditing(_ obj: Notification) { finish() }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if !isFinished, view.submit(control.stringValue) { return finishAndHandle() }
                textView.selectAll(nil)
                NSAccessibility.post(element: control, notification: .announcementRequested,
                                     userInfo: [.announcement: "Not a length. Try 45m, 1h30m or 15m tea.",
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
                return true
            case #selector(NSResponder.cancelOperation(_:)): return finishAndHandle()
            default: return false
            }
        }

        private func finishAndHandle() -> Bool {
            finish()
            return true
        }
    }
}

/// What Home says. Pip speaks for itself when something is going on.
enum HomeWords {
    static func line(mood: CompanionMood, at date: Date, calendar: Calendar = .current) -> String {
        switch mood {
        case .poked: return "Hey!"
        case .annoyed: return "Please stop."
        case .dizzy: return "Whoa…"
        case .dancing: return "I like this one."
        case .celebrating: return "All done!"
        case .startled: return "Something broke."
        case .waiting: return "You're needed."
        case .swallowing: return "Drop it here."
        case .calm, .curious, .working, .sleepy: break
        }
        return switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        case 18..<23: "Good evening"
        default: "Still up?"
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
        VStack(alignment: .leading, spacing: openSize.scale(12)) {
            HStack(spacing: openSize.scale(12)) {
                SharedSlot(activity: activity, role: .symbol, stage: .expanded)
                    .background(RoundedRectangle(cornerRadius: openSize.scale(11), style: .continuous).fill(LiltStyle.accent(content.accent).opacity(0.18)))
                VStack(alignment: .leading, spacing: openSize.scale(2)) {
                    // Words that change while the page is open (a drive ejecting) are replaced,
                    // as in the peek, rather than cross-faded on the presentation's spring.
                    InPlaceSwap(key: content.title) {
                        Text(content.title).font(.system(size: openSize.scale(15), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                    }
                    .morphTitle(activity)
                    // A question is there to be read whole, if there is room.
                    .lineLimit(activity.holdsPeek && content.subtitle == nil ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = content.subtitle {
                        // A built-in source's subtitle can be the system's own explanation (why a
                        // drive did not eject); above the action row there is room for a second line.
                        InPlaceSwap(key: subtitle) {
                            Text(subtitle).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.secondary)
                        }
                        .lineLimit(activity.actions.isEmpty ? 1 : 2)
                        .transition(.textReplace(motion ?? MotionSystem()))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: openSize.scale(8))
                if let target = content.countdownTo {
                    Text(timerInterval: .countdown(to: target), countsDown: true)
                        .font(.system(size: openSize.scale(20), weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(LiltStyle.accent(content.accent))
                }
                Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IslandButtonStyle(size: 26))
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss \(content.title)")
            }
            // As tall as the symbol, so that a second line of words does not push down what is below.
            .frame(height: MorphMetrics.frame(.symbol, activity, .expanded, openSize).height)
            if let progress = content.progress {
                ProgressBar(progress: progress, color: accent ?? LiltStyle.accent(content.accent))
                    .frame(height: openSize.scale(5))
                    .accessibilityRepresentation { ProgressView(value: min(1, max(0, progress))) }
            }
            if !activity.actions.isEmpty {
                HStack(spacing: openSize.scale(8)) {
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
    @Environment(\.selectedControl) private var selected
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        Button { actions?.performAction(activityID, action.id) } label: {
            HStack(spacing: compact ? 5 : openSize.scale(5)) {
                if let symbol = action.symbol {
                    Image(systemName: symbol).font(.system(size: compact ? 10 : openSize.scale(11), weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(action.title).lineLimit(1)
            }
        }
        .buttonStyle(ActionPillStyle(destructive: action.role == .destructive, compact: compact))
        .overlay {
            if selected == .action(action.id) { Capsule(style: .circular).strokeBorder(LiltStyle.primary, lineWidth: 2) }
        }
        .fixedSize(horizontal: false, vertical: true)
        // Before the space beside the row, so words are cut only when the row is full.
        .layoutPriority(1)
        // Its own button wherever it sits, labelled with the action's title ("Eject", "Join").
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(action.title))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { actions?.performAction(activityID, action.id) }
    }
}

struct ActionPillStyle: ButtonStyle {
    let destructive: Bool
    /// In a peek, whose size does not change with the open size.
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        StyledActionPill(configuration: configuration, destructive: destructive, compact: compact)
    }

    private struct StyledActionPill: View {
        let configuration: ButtonStyleConfiguration
        let destructive: Bool
        let compact: Bool
        @LocalState private var hovering = false
        @Environment(\.islandOpenSize) private var openSize
        @Environment(\.islandMotion) private var motion

        var body: some View {
            let base = destructive ? LiltStyle.warning : Color.white
            configuration.label
                .font(.system(size: compact ? 11 : openSize.scale(12), weight: .semibold, design: .rounded))
                .foregroundStyle(destructive ? LiltStyle.warning : LiltStyle.primary)
                .padding(.horizontal, compact ? 8 : openSize.scale(11))
                .frame(height: compact ? IslandLayout.peekActionSize.height : openSize.scale(26))
                .frame(maxWidth: compact ? .infinity : nil)
                .background(Capsule().fill(base.opacity(configuration.isPressed ? 0.26 : (hovering ? 0.20 : 0.14))))
                .overlay(Capsule().strokeBorder(base.opacity(hovering ? 0.22 : 0), lineWidth: 0.75))
                .contentShape(Capsule())
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.94))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

struct ProgressBar: View {
    let progress: Double
    let color: Color
    /// It follows a finger, so it is where the finger is.
    var isHeld = false
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let spring = (motion ?? MotionSystem()).progressSpring
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(LiltStyle.track)
                Capsule().fill(color).frame(width: max(proxy.size.height, proxy.size.width * min(1, max(0, progress))))
            }
        }
        .jumpsWithReduceMotion()
        .animation(isHeld ? nil : spring.map { .spring(response: $0.response, dampingFraction: $0.dampingRatio) }, value: progress)
    }
}

struct TimerExpanded: View {
    let activity: Activity
    let timer: TimerContent
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let name = PageLabel(page: .activity(activity.id), activity: activity).title
        HStack(spacing: openSize.scale(16)) {
            SharedSlot(activity: activity, role: .ring, stage: .expanded)
            VStack(alignment: .leading, spacing: openSize.scale(2)) {
                SharedSlot(activity: activity, role: .remaining, stage: .expanded)
                HStack(spacing: 0) {
                    switch timer.phase {
                    case .running, .paused:
                        EditableName(name: name, rename: { actions?.renameTimer(activity.id, $0) }, editing: { send(.editing($0)) })
                    case .finished, .stopped:
                        Text(name)
                    }
                    InPlaceSwap(key: state) { Text(state).fixedSize() }
                    if let focus = timer.focus, showsRound {
                        FocusRound(focus: focus, isDone: timer.isFinished).padding(.leading, openSize.scale(7))
                    }
                }
                .font(.system(size: openSize.scale(12), weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
                .lineLimit(1)
            }
            // The buttons keep their width. A long name is cut.
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: openSize.scale(10)) {
                switch timer.phase {
                case .running:
                    adjusting(name, isRunning: true)
                case .paused:
                    adjusting(name, isRunning: false)
                case .finished:
                    if let focus = timer.focus {
                        Button(focus.nextActionTitle) { actions?.advanceFocus(activity.id) }
                            .buttonStyle(PillButtonStyle(tint: LiltStyle.tint(for: timer)))
                            .fixedSize()
                    }
                case .stopped:
                    Button("Undo") { actions?.undoTimer() }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                        .accessibilityLabel("Undo stopping \(name)")
                }
                // It keeps its place on a stopped timer, dimmed, and takes a second press, which
                // changes nothing: without it that press would reach the island and close it.
                Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IslandButtonStyle(size: 32))
                    .help(timer.isFinished ? "Dismiss \(name)" : "Stop \(name)")
                    .accessibilityLabel(timer.isFinished ? "Dismiss \(name)" : "Stop \(name)")
                    .opacity(timer.isStopped ? 0.4 : 1)
                    .accessibilityHidden(timer.isStopped)
            }
        }
        // The half of the ring's line that is drawn outside its frame.
        .padding(.bottom, MorphMetrics.ringLineWidth(.expanded, openSize) / 2)
    }

    @ViewBuilder private func adjusting(_ name: String, isRunning: Bool) -> some View {
        Button { actions?.extendTimer(activity.id, 60) } label: { Text("+1").font(.system(size: openSize.scale(12), weight: .bold, design: .rounded)) }
            .buttonStyle(IslandButtonStyle(size: 32))
            .help("Add a minute to \(name)")
            .accessibilityLabel("Add a minute to \(name)")
        let toggle = isRunning ? "Pause \(name)" : "Resume \(name)"
        Button { actions?.toggleTimer(activity.id) } label: { Image(systemName: isRunning ? "pause.fill" : "play.fill") }
            .buttonStyle(IslandButtonStyle(size: 32, prominent: true))
            .help(toggle)
            .accessibilityLabel(toggle)
    }

    /// What follows the name, unless the timer simply runs.
    private var state: String {
        switch timer.phase {
        case .running: ""
        case .paused: " · Paused"
        case .finished: showsRound ? "" : " · Finished"
        case .stopped: " · Stopped"
        }
    }

    /// There is room beside the name for the round or for a word about the timer. "Done" stands above both.
    private var showsRound: Bool {
        switch timer.phase {
        case .running, .finished: timer.focus != nil
        case .paused, .stopped: false
        }
    }
}

/// A dot for each focus block of the round: filled when done, an open ring while it runs.
private struct FocusRound: View {
    let focus: FocusSession
    /// The block that runs has ended, and nothing has been started since.
    let isDone: Bool
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let round = focus.round
        HStack(spacing: openSize.scale(4)) {
            ForEach(0..<focus.blocksBeforeLongBreak, id: \.self) { block in
                let isFilled = block < round.done || (isDone && block == round.running)
                Circle()
                    .fill(isFilled ? LiltStyle.timer : (block == round.running ? .clear : LiltStyle.track))
                    .overlay { if block == round.running { Circle().strokeBorder(LiltStyle.timer, lineWidth: openSize.scale(1.5)) } }
                    .frame(width: openSize.scale(7), height: openSize.scale(7))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(focus.cycleBadge)
    }
}

/// A name that a click turns into a text field in the same place. Return, a click elsewhere or
/// anything that takes the field away keeps what was typed; Escape does not.
private struct EditableName: View {
    let name: String
    let rename: (String) -> Void
    let editing: (Bool) -> Void
    @LocalState private var isEditing = false
    @LocalState private var hovering = false

    var body: some View {
        if isEditing {
            NameField(name: name) { typed in
                isEditing = false
                hovering = false
                if let typed { rename(typed) }
                editing(false)
            }
            .background(highlight.opacity(0.14))
        } else {
            Button {
                isEditing = true
                editing(true)
            } label: {
                Text(name)
                    .foregroundStyle(hovering ? LiltStyle.primary : LiltStyle.secondary)
                    .background(highlight.opacity(hovering ? 0.14 : 0))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Rename \(name)")
            .accessibilityLabel("Rename \(name)")
        }
    }

    private var highlight: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white).padding(.horizontal, -4).padding(.vertical, -1)
    }
}

/// A text field that takes the keyboard as it appears, with the name selected. SwiftUI's own field
/// gets the keyboard only in the active app, and Lilt never is that.
private struct NameField: NSViewRepresentable {
    let name: String
    /// Called once with what was typed, or with nil after Escape.
    let done: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: name)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: context.environment.islandOpenSize.scale(12), weight: .medium)
        field.textColor = NSColor(LiltStyle.primary)
        field.setAccessibilityLabel("Name")
        field.delegate = context.coordinator
        return field
    }

    /// `done` stays the one it began with: a redraw after Escape must not make the field's removal count as keeping.
    func updateNSView(_ field: Field, context: Context) {}

    /// The page is going away under the field.
    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        coordinator.finish(keeping: field.stringValue)
    }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private var done: ((String?) -> Void)?

        init(done: @escaping (String?) -> Void) {
            self.done = done
        }

        func finish(keeping typed: String?) {
            guard let done else { return }
            self.done = nil
            done(typed)
        }

        /// Return, Tab and a click elsewhere end the editing.
        func controlTextDidEndEditing(_ notification: Notification) {
            finish(keeping: (notification.object as? NSTextField)?.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            finish(keeping: nil)
            return true
        }
    }
}

struct BatteryExpanded: View {
    let activity: Activity
    let battery: BatteryContent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(16)) {
            SharedSlot(activity: activity, role: .symbol, stage: .expanded)
            VStack(alignment: .leading, spacing: openSize.scale(2)) {
                Text("\(Int((battery.level * 100).rounded()))%")
                    .font(.system(size: openSize.scale(30), weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(LiltStyle.primary)
                InPlaceSwap(key: status) {
                    Text(status).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.secondary)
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

/// Files kept on the island. Drag one out to use it; hover or right-click to remove it. Older files that
/// do not fit the row are a page away, behind the chevron on the left.
struct ShelfExpanded: View {
    let shelf: ShelfContent
    let dropping: Bool
    let width: Double
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.shelfSelection) private var selection
    @Environment(\.companion) private var companion
    private var tileHeight: CGFloat { openSize.scale(ShelfItemView.tileSize.height) }

    var body: some View {
        let row = ShelfRow(width: width, size: openSize)
        let shown = ShelfPage(turned: selection.turned, files: shelf.items.count, dropping: dropping, row: row)
        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            HStack(spacing: openSize.scale(6)) {
                if dropping, let companion {
                    PipView(mood: .swallowing, tint: companion.skin.primaryColor, size: openSize.scale(22), isTiny: true)
                        .accessibilityHidden(true)
                }
                if !dropping, !selection.paths.isEmpty {
                    Text("\(selection.paths.count) selected")
                        .font(.system(size: openSize.scale(12), weight: .semibold))
                        .foregroundStyle(LiltStyle.defaultAccent)
                        .fixedSize()
                    if selection.paths.count > 1 || selection.focus != nil {
                        Text(selection.paths.count > 1 ? "Drag them out together" : "Space to preview")
                            .font(.system(size: openSize.scale(12)))
                            .foregroundStyle(LiltStyle.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                } else {
                    Text(dropping ? "Drop to keep it here" : shelf.summary(shown))
                        .font(.system(size: openSize.scale(12), weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if !dropping {
                    if shelf.items.count > 1 {
                        Button { send(.shelfSelection(.all)) } label: {
                            Label("All", systemImage: "square.stack")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                        .overlay {
                            ShelfPickup(files: shelf.items.filter(\.isAvailable)) { _ in send(.shelfSelection(.all)) }
                                .accessibilityHidden(true)
                        }
                        .help("Drag all files together or click to select all")
                        .accessibilityLabel("Select all files")
                    }
                    if shelf.removed > 0 {
                        Button("Undo") { actions?.undoShelf() }
                            .buttonStyle(PillButtonStyle())
                            .fixedSize()
                    }
                    // On an empty shelf it stays, dimmed, and takes a second press: without it, or
                    // disabled, that press would reach the island behind it and close it.
                    Button("Clear") { actions?.clearShelf() }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                        .help("Remove every file from the shelf. The files stay where they are.")
                        .opacity(shelf.items.isEmpty ? 0.4 : 1)
                        .accessibilityHidden(shelf.items.isEmpty)
                }
            }
            // As tall as its buttons also without them, so the tiles stay where they are when a drag comes.
            .frame(height: openSize.scale(26))
            HStack(spacing: row.gap) {
                if shown.number < shown.count {
                    pager("chevron.left", help: "\(shown.items.lowerBound) older") { turn(to: shown.number) }
                }
                ForEach(shelf.items[shown.items]) { item in
                    ShelfItemView(item: item, files: selection.pickup(shelf.items, dragging: item), send: send)
                }
                if shown.number > 1 {
                    pager("chevron.right", help: "Newer") { turn(to: shown.number - 2) }
                }
                if dropping {
                    RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .foregroundStyle(LiltStyle.tertiary)
                        .frame(width: row.tile, height: tileHeight)
                        .overlay(Image(systemName: "plus").font(.system(size: openSize.scale(16), weight: .semibold)).foregroundStyle(LiltStyle.secondary))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            // Also without a file, after the last one was removed.
            .frame(height: tileHeight)
            .jumpsWithReduceMotion()
        }
        .background {
            if !selection.paths.isEmpty {
                Color.clear.contentShape(Rectangle()).onTapGesture { send(.shelfSelection(.clear)) }
            }
        }
        .task {
            // Files can move or disappear while the shelf is open; a few dozen checks every few seconds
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
            send(.shelfSelection(.turn(newPage)))
        }
    }

    private func pager(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        ShelfPagerButton(symbol: symbol, help: help, height: tileHeight, action: action)
    }
}

private struct ShelfPagerButton: View {
    let symbol: String
    let help: String
    let height: CGFloat
    let action: () -> Void
    @LocalState private var hovering = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: openSize.scale(12), weight: .semibold))
                .foregroundStyle(hovering ? LiltStyle.primary : LiltStyle.secondary)
                .frame(width: openSize.scale(26), height: height)
                .background(RoundedRectangle(cornerRadius: openSize.scale(10), style: .continuous).fill(Color.white.opacity(hovering ? 0.14 : 0.06)))
                .overlay(RoundedRectangle(cornerRadius: openSize.scale(10), style: .continuous).strokeBorder(Color.white.opacity(hovering ? 0.16 : 0), lineWidth: 0.75))
                .contentShape(Rectangle())
        }
        .buttonStyle(ShelfPagerButtonStyle())
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(Text(help))
    }
}

private struct ShelfPagerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PressDip(isPressed: configuration.isPressed, scale: 0.92))
    }
}

/// File icons for shelf and tray tiles, kept for reuse. They are read on a Dispatch queue, through
/// the icons' own gate for each disk, like the dates of `ShelfThumbnails`: tiles on a slow disk hold
/// a handful of that queue's threads, and none of the main thread or Swift's cooperative pool, and
/// they hold up no other disk. AppKit's `icon(forFile:)` is not tied to the main thread.
@MainActor
final class FileIconCache {
    static let shared = FileIconCache()
    private let cache = NSCache<NSString, NSImage>()
    private var gates = DiskGates(limit: ShelfLedger.maximumChecksInFlight)
    private let read: @Sendable (String) -> NSImage?

    init(read: @escaping @Sendable (String) -> NSImage? = {
        // A missing file gets the icon of a blank page. Looking for the file last also catches one
        // that went away while its icon was read.
        let icon = NSWorkspace.shared.icon(forFile: $0)
        return FileManager.default.fileExists(atPath: $0) ? icon : nil
    }) {
        self.read = read
        // One full shelf. The files of tiles long gone would otherwise add up, at about 50 KB each.
        cache.countLimit = ShelfContent.maximumItems
    }

    func cached(_ path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    /// Tiles on screen hold their own icon.
    func trim() { cache.removeAllObjects() }

    /// The file's icon, or nil when there is no file, or the tile that asked has gone away or now
    /// shows another file.
    func icon(for path: String) async -> NSImage? {
        if let image = cached(path) { return image }
        let gate = gates.gate(for: path)
        guard await gate.acquire() else { return nil }
        defer { gate.release() }
        guard !Task.isCancelled else { return nil }
        let image = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [read] in continuation.resume(returning: read(path)) }
        }
        if let image { cache.setObject(image, forKey: path as NSString) }
        return Task.isCancelled ? nil : image
    }
}

/// QuickLook thumbnails for shelf tiles. One is asked for only while its tile is on screen, made
/// by QuickLook off the main thread at the tile's size in pixels, and kept in a small cache
/// (`ThumbnailCache`). A tile that goes away cancels its request. The file's date is read on a
/// Dispatch queue, through the thumbnails' own gate, at most `ShelfLedger.maximumChecksInFlight`
/// at once on each disk, so a slow path cannot pile up on the cooperative pool or outlive the shelf as an
/// unbounded queue. Nothing runs at rest.
@MainActor
final class ShelfThumbnails {
    static let shared = ShelfThumbnails()
    private var cache = ThumbnailCache<NSImage>()
    /// The thumbnails' own gate for each disk. It allows 4 at once, the same limit as the shelf's
    /// file checks: a handful of stuck reads, never one per tile.
    private static var gates = DiskGates(limit: ShelfLedger.maximumChecksInFlight)

    /// Tiles on screen hold their own thumbnail.
    func trim() { cache.removeAll() }

    /// The last thumbnail made for this file at this size, whatever its date.
    func peek(_ key: ThumbnailKey) -> NSImage? { cache.peek(key) }

    /// A thumbnail of the file as it is now, or nil when it has none (the tile keeps its icon).
    func thumbnail(for key: ThumbnailKey, side: CGFloat, scale: CGFloat) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let path = key.path
        let gate = Self.gates.gate(for: path)
        guard await gate.acquire() else { return nil }
        defer { gate.release() }
        guard !Task.isCancelled else { return nil }
        let modified = await Self.modificationDate(of: path)
        guard !Task.isCancelled else { return nil }
        if let image = cache.image(for: key, modified: modified) { return image }
        guard let picture = await ThumbnailJob().run(path: path, side: side, scale: scale) else {
            // No thumbnail. Drop a stale one, but not when this tile merely went away: another
            // tile of the same file may have just stored its picture.
            if !Task.isCancelled { cache.remove(key) }
            return nil
        }
        let image = NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) / scale, height: CGFloat(picture.height) / scale))
        cache.store(image, for: key, modified: modified, bytes: ThumbnailLimits.bytes(width: picture.width, height: picture.height))
        return image
    }

    /// The file's modification date, off the cooperative pool. A hung volume blocks this queue,
    /// not a pool thread; the gate above is what keeps those blocked reads few. A tile that goes
    /// away before the read starts skips it. A read that has already entered the file call runs
    /// to the end, which is why the gate exists.
    private nonisolated static func modificationDate(of path: String) async -> Date? {
        let stop = StopFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let date: Date? = stop.isStopped
                        ? nil
                        : (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                    continuation.resume(returning: date)
                }
            }
        } onCancel: {
            stop.stop()
        }
    }
}

/// Set when a thumbnail's tile goes away, and read on the file queue before the date read starts.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}

/// One QuickLook request. Submit and cancel run on different threads. `WorkSubmission` decides
/// which wins, so a cancel that arrives before the request exists is not lost, and one that
/// arrives while the request is being handed off is applied once that hand-off returns.
private final class ThumbnailJob: @unchecked Sendable {
    private let lock = NSLock()
    private var submission = WorkSubmission()
    private var request: QLThumbnailGenerator.Request?
    private var continuation: CheckedContinuation<CGImage?, Never>?

    func run(path: String, side: CGFloat, scale: CGFloat) async -> CGImage? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.start(continuation, path: path, side: side, scale: scale)
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func start(_ continuation: CheckedContinuation<CGImage?, Never>, path: String, side: CGFloat, scale: CGFloat) {
        lock.lock()
        if submission.isFinished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        let step = submission.prepare()
        lock.unlock()
        guard step == .submit else {
            resume(nil)
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side),
                                                   scale: scale, representationTypes: .thumbnail)
        lock.lock()
        if submission.isFinished {
            lock.unlock()
            return
        }
        self.request = request
        lock.unlock()
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            self?.resume(representation?.cgImage)
        }
        lock.lock()
        let follow = submission.finishedSubmitting()
        lock.unlock()
        if follow == .cancel {
            QLThumbnailGenerator.shared.cancel(request)
        }
    }

    private func cancel() {
        lock.lock()
        let step = submission.cancel()
        let request = self.request
        lock.unlock()
        if step == .cancel, let request {
            QLThumbnailGenerator.shared.cancel(request)
        }
        resume(nil)
    }

    private func resume(_ image: CGImage?) {
        lock.lock()
        guard submission.finish() else {
            lock.unlock()
            return
        }
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: image)
    }
}

/// The file's name under a tile: one line when it fits, otherwise two, with an ellipsis only
/// in the middle of the second line. A file that is not available has "Not found" as its second line.
private struct ShelfNameCaption: View {
    let item: ShelfItem
    @Environment(\.islandOpenSize) private var openSize

    private var fontSize: CGFloat { openSize.scale(9.5) }
    private var width: CGFloat { openSize.scale(ShelfItemView.tileSize.width - 6) }

    /// A point inside the frame, so SwiftUI's own rounding cannot clip the line we measured.
    private func fits(_ text: String) -> Bool {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .medium)]).width <= width - 1
    }

    private var lines: [String] {
        let name = item.link?.host ?? item.name
        guard item.isAvailable else { return [ShelfName.shortened(name, fits: fits)] }
        let lines = ShelfName.lines(name, fits: fits)
        if lines.count == 2, lines[1].count == 1, !lines[1].contains("…") { return [name] }
        return lines
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
            }
            if !item.isAvailable {
                Text(ShelfFile.notFound).lineLimit(1).foregroundStyle(LiltStyle.warning)
            }
        }
        .font(.system(size: fontSize, weight: .medium))
        .foregroundStyle(LiltStyle.secondary)
        .multilineTextAlignment(.center)
        .frame(width: width)
    }
}

/// What a drag of a shelved file carries: the file itself, by URL, so Finder copies it under its
/// own name. `NSItemProvider(contentsOf:)` offers the file's content first, and SwiftUI turns that
/// into a file promise named after the type ("rich text (RTF).rtf"). Reads nothing from disk.
enum ShelfDrag {
    static func provider(for item: ShelfItem) -> NSItemProvider {
        // An empty provider starts no drag.
        guard item.isAvailable else { return NSItemProvider() }
        return NSItemProvider(object: item.url as NSURL)
    }
}

extension ShelfItem {
    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    /// The icon of the file's kind, which is the file's own unless it was given one, as apps are. It comes
    /// from the name alone, so a tile has it in its first frame, and on a disk that does not answer.
    var kindIcon: NSImage { NSWorkspace.shared.icon(for: ShelfFile.type(name: name, isDirectory: isDirectory)) }
}

/// A file on the shelf: its thumbnail (images, PDFs, videos) or icon, and its name on up to two
/// lines. VoiceOver reads the name and kind; the path is only the tooltip. A file that is not
/// available keeps the picture it had, dimmed, and nothing is read from its path.
struct ShelfItemView: View {
    let item: ShelfItem
    @Environment(\.islandActions) private var actions
    @Environment(\.displayScale) private var displayScale
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @LocalState private var hovering = false
    @LocalState private var icon: NSImage?
    @LocalState private var thumbnail: NSImage?

    /// At the Standard open size.
    static let tileSize = CGSize(width: 64, height: 76)
    private var imageSide: CGFloat { openSize.scale(38) }

    let files: [ShelfItem]
    let send: (IslandEvent) -> Void
    @Environment(\.shelfSelection) private var selection
    private var selected: Bool { selection.paths.contains(item.path) }

    init(item: ShelfItem, files: [ShelfItem]? = nil, send: @escaping (IslandEvent) -> Void = { _ in }) {
        self.item = item
        self.files = files ?? (item.isAvailable ? [item] : [])
        self.send = send
        _icon = LocalState(initialValue: FileIconCache.shared.cached(item.path))
    }

    private var wantsThumbnail: Bool { item.isAvailable && ShelfFile.wantsThumbnail(name: item.name, isDirectory: item.isDirectory) }
    private var thumbnailKey: ThumbnailKey { ThumbnailKey(path: item.path, side: imageSide, scale: displayScale) }

    var body: some View {
        // A thumbnail made before shows at once (turning shelf pages, reopening) while a current one is checked for.
        let picture = thumbnail ?? ShelfThumbnails.shared.peek(thumbnailKey)
        let hoverDuration = (motion ?? MotionSystem()).hoverDuration
        VStack(spacing: openSize.scale(3)) {
            Group {
                if item.link != nil {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: imageSide - 2))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, LiltStyle.defaultAccent)
                } else if let picture {
                    Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: openSize.scale(3), style: .continuous))
                } else {
                    Image(nsImage: icon ?? item.kindIcon).resizable().interpolation(.high)
                }
            }
            .frame(width: imageSide, height: imageSide)
            .opacity(item.isAvailable ? 1 : 0.45)
            ShelfNameCaption(item: item)
        }
        .padding(.top, openSize.scale(5))
        .frame(width: openSize.scale(Self.tileSize.width), height: openSize.scale(Self.tileSize.height), alignment: .top)
        .background {
            let shape = RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous)
            shape.fill(selected ? LiltStyle.defaultAccent.opacity(0.26) : Color.white.opacity(hovering ? 0.13 : 0.06))
            if selected {
                shape.strokeBorder(LiltStyle.defaultAccent, lineWidth: selection.focus == item.path ? 2.5 : 1)
            } else if hovering {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
            }
        }
        .magneticSurface(maxTilt: 5, maxShift: 1.5, cornerRadius: openSize.scale(12), spotlightOpacity: 0.12)
        .overlay {
            ShelfPickup(files: files) { event in
                if event.modifierFlags.contains(.shift) { send(.shelfSelection(.extend(item.path))) }
                else if event.modifierFlags.contains(.command) { send(.shelfSelection(.toggle(item.path))) }
                else if event.clickCount < 2 { send(.shelfSelection(.only(item.path))) }
                else if let link = item.link { NSWorkspace.shared.open(link) }
                else if item.isAvailable { actions?.openShelfItem(item) }
            }
        }
        .overlay(alignment: .topTrailing) {
            // Inside the tile: the pointer has to stay on the tile to keep the button there.
            Button { actions?.removeShelfItems([item.path]) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: openSize.scale(15))).foregroundStyle(.white.opacity(0.85))
                    .frame(width: openSize.scale(24), height: openSize.scale(24))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            .accessibilityHidden(!hovering)
            .accessibilityLabel("Remove from Shelf")
            .help("Remove from Shelf. \(ShelfFile.staysInPlace).")
        }
        .animation(.easeOut(duration: hoverDuration), value: hovering)
        .onHover { hovering = $0 }
        // Asked for again when the file comes back.
        .task(id: item) {
            guard item.isAvailable, item.link == nil else { return }
            if let read = await FileIconCache.shared.icon(for: item.path) { icon = read }
        }
        .task(id: wantsThumbnail ? thumbnailKey : nil) {
            guard wantsThumbnail else { return }
            let made = await ShelfThumbnails.shared.thumbnail(for: thumbnailKey, side: imageSide, scale: displayScale)
            if !Task.isCancelled { thumbnail = made }
        }
        // One element named by the file's name and kind. Its children (and their tooltips) are not
        // read, so the path is never spoken as the label; removing works without the hover button.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(ShelfFile.spokenLabel(for: item)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: Text(selected ? "Deselect" : "Select")) { send(.shelfSelection(.toggle(item.path))) }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(item.isAvailable ? "drag out to use" : ""))
        .accessibilityAction(named: Text("Remove from Shelf")) { actions?.removeShelfItems([item.path]) }
        .help(item.isAvailable ? item.path : "\(ShelfFile.notFound). Last seen at \(item.path)")
        .contextMenu {
            if let link = item.link {
                Button("Open Link") { NSWorkspace.shared.open(link) }
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([link as NSURL])
                }
                Button("Copy as Text") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.absoluteString, forType: .string)
                }
            } else {
                Button("Open") { actions?.openShelfItem(item) }.disabled(!item.isAvailable)
                if item.isAvailable && !item.isDirectory {
                    let targets = (selected && files.count > 1) ? files : [item]
                    let names = targets.map(\.name), leading = FileTransformPlan.leadingTransforms(for: names)
                    let transforms = FileTransformPlan.availableTransforms(for: names).filter { !leading.contains($0) }
                    transformButtons(leading, targets)
                    if !transforms.isEmpty {
                        Menu("Transform") { transformButtons(transforms, targets) }
                    }
                }
            }
            Button("Show in Finder") { actions?.showShelfItemInFinder(item) }.disabled(!item.isAvailable)
            Divider()
            Button { actions?.removeShelfItems([item.path]) } label: {
                Text("Remove from Shelf")
                if item.isAvailable { Text(ShelfFile.staysInPlace) }
            }
        }
    }

    private func transformButtons(_ kinds: [FileTransformKind], _ targets: [ShelfItem]) -> some View {
        ForEach(kinds) { kind in
            Button { actions?.transformShelfItems(kind, targets.map(\.url)) } label: { Label(kind.title, systemImage: kind.symbol) }
        }
    }
}
