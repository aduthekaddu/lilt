import AppKit
import SwiftUI

/// Lets something that is not a scroll view be scrolled like one. An empty scroll view lies over it, so that a wheel, two
/// fingers, their momentum and the page swipe work as everywhere else in the island, and tells where it is. Clicks go
/// through it.
struct ScrollReader: NSViewRepresentable {
    /// Where the content is by itself, and the furthest it goes.
    let place: CGFloat
    let end: CGFloat
    let scrolled: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollReaderView { ScrollReaderView() }

    func updateNSView(_ view: ScrollReaderView, context: Context) {
        view.scrolled = scrolled
        view.show(place: place, end: end)
    }
}

final class ScrollReaderView: NSScrollView {
    private final class Sheet: NSView {
        override var isFlipped: Bool { true }
    }

    var scrolled: (CGFloat) -> Void = { _ in }
    private var place: CGFloat = 0, end: CGFloat = 0
    /// Lilt moves the sheet itself, which nobody should hear of.
    private var isFollowing = false
    private var watch: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = false
        horizontalScrollElasticity = .none
        documentView = Sheet()
        contentView.postsBoundsChangedNotifications = true
        watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isFollowing else { return }
                self.scrolled(min(self.end, max(0, self.contentView.bounds.minY)))
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { watch.map(NotificationCenter.default.removeObserver) }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    /// Only scrolling is for it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
    }

    func show(place: CGFloat, end: CGFloat) {
        (self.place, self.end) = (place, end)
        follow()
    }

    override func layout() {
        super.layout()
        follow()
    }

    private func follow() {
        guard bounds.height > 0 else { return }
        isFollowing = true
        defer { isFollowing = false }
        let size = NSSize(width: contentView.bounds.width, height: bounds.height + end)
        if documentView?.frame.size != size { documentView?.setFrameSize(size) }
        if contentView.bounds.minY != place { contentView.setBoundsOrigin(NSPoint(x: 0, y: place)) }
    }
}
