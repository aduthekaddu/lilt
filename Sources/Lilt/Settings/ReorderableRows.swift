import AppKit
import LiltCore
import SwiftUI

/// Rows the user puts in order: by dragging them, with the arrow keys on a row's grip, from a row's menu, or with VoiceOver.
///
/// A held row follows the pointer itself and the others make room on a spring. When it is let go it takes the pointer's
/// speed with it into its place.
struct ReorderableRows<Item: Hashable, Content: View>: View {
    let items: [Item]
    /// How many of them, from the first, can move. The others stay at the end.
    let movable: Int
    let motion: MotionSystem
    let haptics: Bool
    /// The page the rows are on, so a row can be dragged to a place that is out of sight.
    let scroll: ScrollViewProxy
    let title: (Item) -> String
    /// Its id in the search, if it has one.
    var searchID: (Item) -> String? = { _ in nil }
    let move: (Item, Int) -> Void
    @ViewBuilder let content: (Item) -> Content

    private static var rowHeight: Double { 42 }
    private static var space: String { "rows" }

    private struct Place: Hashable { var index: Int }

    @LocalState private var held: (item: Item, drag: RowDrag)?
    /// The row held last, which stays above the others on its way into its place.
    @LocalState private var top: Item?
    @LocalState private var hovered: Item?
    /// Goes back to false also when the system takes the pointer away in the middle of a drag.
    @GestureState private var isDragging = false
    @FocusState private var focus: Item?
    @Environment(\.foundItem) private var found

    var body: some View {
        ZStack(alignment: .top) {
            // The places. The rows above them are moved by hand, so these hold the list's height and what scrolls into view.
            VStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    Color.clear
                        .frame(height: Self.rowHeight)
                        .overlay(alignment: .bottom) { if index < items.count - 1 { Divider().padding(.leading, 28) } }
                        .id(Place(index: index))
                        .background {
                            if let id = searchID(items[index]) { ItemLight(isLit: found == id).padding(.vertical, 5).id(id) }
                        }
                }
            }
            .accessibilityHidden(true)
            .preference(key: SettingsItemsKey.self, value: Set(items.compactMap(searchID)))
            ForEach(Array(items.enumerated()), id: \.element) { index, item in row(item, at: index) }
        }
        .coordinateSpace(.named(Self.space))
        .onChange(of: isDragging) { if !isDragging { held = nil } }
    }

    private func row(_ item: Item, at index: Int) -> some View {
        let isHeld = held?.item == item, canMove = index < movable && movable > 1
        let y = if let held, isHeld { held.drag.offset } else { Double(index) * Self.rowHeight }
        return HStack(spacing: 10) {
            grip(item, at: index, isLit: isHeld || hovered == item).opacity(canMove ? 1 : 0).disabled(!canMove).accessibilityHidden(!canMove)
            content(item)
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.22), radius: 9, y: 4)
                .padding(.horizontal, -7)
                .opacity(isHeld ? 1 : 0)
        }
        .scaleEffect(isHeld && !motion.reduceMotion ? 1.015 : 1)
        .animation(animation(.micro), value: isHeld)
        .offset(y: y)
        .animation(isHeld ? nil : animation(.shift), value: y)
        .zIndex(isHeld ? 2 : top == item ? 1 : 0)
        .onHover { isInside in if isInside { hovered = item } else if hovered == item { hovered = nil } }
        .gesture(dragging(item, at: index), including: canMove ? .all : .subviews)
        .contextMenu {
            if canMove {
                Button("Move Up") { step(item, from: index, to: index - 1) }.disabled(index == 0)
                Button("Move Down") { step(item, from: index, to: index + 1) }.disabled(index == movable - 1)
                Divider()
                Button("Move to Top") { step(item, from: index, to: 0) }.disabled(index == 0)
                Button("Move to Bottom") { step(item, from: index, to: movable - 1) }.disabled(index == movable - 1)
            }
        }
        // Read in the order they stand in, which is not the order they were made in.
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(Double(items.count - index))
    }

    private func grip(_ item: Item, at index: Int, isLit: Bool) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isLit ? .secondary : .quaternary)
            .frame(width: 18, height: 26)
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .modifier(GrabPointer(isHolding: held?.item == item))
            .focusable(true, interactions: .activate)
            .focused($focus, equals: item)
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                step(item, from: index, to: index + (press.key == .upArrow ? -1 : 1))
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Move \(title(item))"))
            .accessibilityValue(Text("\(index + 1) of \(movable)"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(item, from: index, to: index + 1)
                case .decrement: step(item, from: index, to: index - 1)
                @unknown default: break
                }
            }
    }

    private func dragging(_ item: Item, at index: Int) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged { value in
                var drag = held?.item == item ? held!.drag : RowDrag(row: index, of: movable, rowHeight: Self.rowHeight)
                let slot = drag.slot
                drag.move(by: value.translation.height)
                var change = Transaction()
                change.tracksVelocity = true
                withTransaction(change) {
                    top = item
                    held = (item, drag)
                }
                guard drag.slot != slot else { return }
                if haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
                place(item, at: drag.slot)
            }
            .onEnded { _ in held = nil }
    }

    /// One step with the keyboard, the menu or VoiceOver, which says where the row went.
    private func step(_ item: Item, from index: Int, to target: Int) {
        guard (0..<movable).contains(target), target != index else { return }
        top = item
        place(item, at: target)
        AccessibilityNotification.Announcement("\(title(item)), \(target + 1) of \(movable)").post()
    }

    private func place(_ item: Item, at index: Int) {
        move(item, index)
        withAnimation(animation(.shift)) { scroll.scrollTo(Place(index: index)) }
    }

    /// Nil with Reduce Motion: a row is then in its new place at once.
    private func animation(_ token: MotionToken) -> Animation? {
        guard !motion.reduceMotion else { return nil }
        let spring = motion.spring(token)
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }
}

/// An open hand over what can be dragged, and a closed one while it is.
private struct GrabPointer: ViewModifier {
    let isHolding: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.pointerStyle(isHolding ? .grabActive : .grabIdle) } else { content }
    }
}
