import LiltCore
import SwiftUI

/// What the host publishes for a sideways page gesture. `lilt state` reads the first four fields.
struct PageSwipeReading: Equatable {
    var active = false
    var axis = PageSwipe.Axis.none
    var offset = 0.0
    var committed = false
    /// The page the gesture started on. The strip stays attached to it after the model page changes.
    var anchor: ExpandedPage?
    /// Body width locked when the fingers went down.
    var width = 0.0
    /// Slots draw their own elements, so both pages of the strip have artwork.
    var drawsInline = false
    /// The morph layer inserts and removes without a fade while the strip takes over.
    var morphQuiet = false
    /// The body is the sliding pair rather than the single page.
    var sliding = false
    /// Content width of the one neighbour on screen. Zero when the strip is the anchor alone.
    var neighborWidth = 0.0
    /// Island size while the strip is moving. Zero at rest, when the page's own size is used.
    /// Both follow the offset, so the height arrives with the page.
    var islandWidth = 0.0
    var islandHeight = 0.0
}

/// The open page's body, shared by a button change and the sliding pair.
struct OpenPageBody: View {
    let page: ExpandedPage
    let activity: Activity?

    var body: some View {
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
}

/// One page at rest. During a sideways gesture, the anchor and the one neighbour it is moving
/// toward, clipped to the body. Pages further away are not built.
struct PageSlideBody: View {
    let page: ExpandedPage
    let slide: PageSwipeReading
    let catalog: [ActivityID: Activity]
    let labels: [PageLabel]
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let shown = pages
        let shift = slideShift(shown)
        // A fixed viewport, not a flexible frame. The row is wider than the island; a flexible
        // frame centres that overflow, so the seam between the pages sits in the middle and the
        // settle, which travels one full page, slides the incoming page off the other side.
        let viewport: CGFloat? = slide.sliding && slide.islandWidth > 1
            ? slide.islandWidth - 2 * OpenSpacing(openSize).horizontal
            : nil
        HStack(alignment: .top, spacing: 0) {
            ForEach(shown, id: \.self) { item in
                OpenPageBody(page: item, activity: activity(item))
                    .frame(width: slide.sliding ? columnWidth(item) : nil, alignment: .topLeading)
                    // Ideal height, so a taller neighbour is clipped by the island instead of squeezed.
                    .fixedSize(horizontal: false, vertical: slide.sliding)
                    .frame(maxWidth: slide.sliding ? nil : .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(item)
                    // A button cross-fades. The strip's own removal, including the frame it hands
                    // back to the single page, does not: that page is already where it will rest.
                    .transition(slide.sliding || slide.morphQuiet ? .identity : .pageSwap(motion ?? MotionSystem()))
            }
        }
        // The row is wider than the island. Take its ideal width, or the proposal squeezes both
        // pages into one column and the seam lands in the middle.
        .fixedSize(horizontal: slide.sliding, vertical: false)
        .offset(x: shift)
        .frame(width: viewport, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .animation(nil, value: slide.offset)
        .animation(nil, value: slide.sliding)
        .animation(nil, value: slide.islandWidth)
        .transaction { if slide.sliding || slide.morphQuiet { $0.disablesAnimations = true } }
        .allowsHitTesting(!slide.active)
    }

    private var pages: [ExpandedPage] {
        guard slide.sliding, let anchor = slide.anchor else { return [page] }
        let order = labels.map(\.page)
        guard let index = order.firstIndex(of: anchor) else { return [anchor] }
        if slide.offset > 0.5, index > 0 { return [order[index - 1], anchor] }
        if slide.offset < -0.5, index + 1 < order.count { return [anchor, order[index + 1]] }
        return [anchor]
    }

    /// Column width. The anchor keeps the width the gesture locked; the neighbour keeps its own,
    /// so it does not reflow when the island catches up.
    private func columnWidth(_ item: ExpandedPage) -> CGFloat {
        if item == slide.anchor { return slide.width }
        return slide.neighborWidth > 1 ? slide.neighborWidth : slide.width
    }

    /// The anchor's left edge tracks the offset. A previous page is wider or narrower than the
    /// anchor, and the spring still stops one locked width away, so that side is scaled to park
    /// the neighbour flush: equal widths stay one point per point of finger.
    private func slideShift(_ shown: [ExpandedPage]) -> CGFloat {
        guard slide.sliding else { return 0 }
        guard shown.count == 2, let first = shown.first, shown.last == slide.anchor, slide.offset > 0 else {
            return slide.offset
        }
        let neighbor = columnWidth(first)
        let locked = max(slide.width, 1)
        if slide.offset >= locked { return slide.offset - locked }
        return -neighbor * (1 - slide.offset / locked)
    }

    private func activity(_ page: ExpandedPage) -> Activity? {
        guard case .activity(let id) = page else { return nil }
        return catalog[id]
    }
}
