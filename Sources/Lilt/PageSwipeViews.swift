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

    var body: some View {
        let shown = pages
        let shift = slideShift(shown)
        HStack(spacing: 0) {
            ForEach(shown, id: \.self) { item in
                OpenPageBody(page: item, activity: activity(item))
                    .frame(width: slide.sliding ? slide.width : nil, alignment: .top)
                    .frame(maxWidth: slide.sliding ? nil : .infinity, maxHeight: .infinity, alignment: .top)
                    .id(item)
                    .transition(slide.sliding ? .identity : .pageSwap(motion ?? MotionSystem()))
            }
        }
        .offset(x: shift)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .animation(nil, value: slide.offset)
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

    /// The pair is laid out with the anchor's neighbour beside it. A positive offset has already
    /// placed the previous page on the left, so the strip shifts by one width less than the offset.
    private func slideShift(_ shown: [ExpandedPage]) -> CGFloat {
        guard slide.sliding else { return 0 }
        if shown.count == 2, shown.last == slide.anchor, slide.offset > 0 {
            return slide.offset - slide.width
        }
        return slide.offset
    }

    private func activity(_ page: ExpandedPage) -> Activity? {
        guard case .activity(let id) = page else { return nil }
        return catalog[id]
    }
}
