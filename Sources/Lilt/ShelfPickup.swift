import AppKit
import LiltCore
import SwiftUI

extension ShelfDrag {
    static func writer(for file: ShelfItem) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(file.url.absoluteString, forType: .fileURL)
        item.setString((file.link ?? file.url).absoluteString, forType: .URL)
        return item
    }

    @MainActor
    static func picture(_ files: [ShelfItem]) -> NSImage {
        let image = NSImage(size: NSSize(width: 72, height: 64))
        image.lockFocus()
        defer { image.unlockFocus() }
        for (index, file) in files.prefix(3).enumerated().reversed() {
            let offset = CGFloat(index * 5)
            let icon = FileIconCache.shared.cached(file.path) ?? file.kindIcon
            icon.draw(in: NSRect(x: 4 + offset, y: 4 + offset, width: 48, height: 48))
        }
        if files.count > 1 {
            let label = NSAttributedString(string: String(files.count), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.white
            ])
            let badge = NSRect(x: 42, y: 38, width: 28, height: 22)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 11, yRadius: 11).fill()
            label.draw(at: NSPoint(x: badge.midX - label.size().width / 2, y: badge.midY - label.size().height / 2))
        }
        return image
    }
}

/// SwiftUI's onDrag accepts a single provider. Finder needs a separate writer for each file.
struct ShelfPickup: NSViewRepresentable {
    let files: [ShelfItem]
    var click: (NSEvent) -> Void = { _ in }

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.files = files
        view.click = click
    }

    final class Handle: NSView, NSDraggingSource {
        var files: [ShelfItem] = []
        var click: (NSEvent) -> Void = { _ in }
        private var down: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event) } else { down = event }
        }

        override func mouseUp(with event: NSEvent) {
            defer { down = nil }
            if let down, bounds.contains(convert(event.locationInWindow, from: nil)) { click(down) }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = down?.locationInWindow, !files.isEmpty else { return }
            let point = event.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            down = nil
            let center = convert(point, from: nil)
            let picture = ShelfDrag.picture(files)
            let frame = NSRect(x: center.x - picture.size.width / 2, y: center.y - picture.size.height / 2,
                               width: picture.size.width, height: picture.size.height)
            let items = files.enumerated().map { index, file in
                let item = NSDraggingItem(pasteboardWriter: ShelfDrag.writer(for: file))
                item.setDraggingFrame(frame, contents: index == 0 ? picture : NSImage(size: picture.size))
                return item
            }
            beginDraggingSession(with: items, event: event, source: self).draggingFormation = .none
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }
}

extension ShelfRow {
    @MainActor
    init(width: Double, size: OpenSize) {
        self.init(width: width, tile: size.scale(ShelfItemView.tileSize.width), gap: size.scale(8))
    }
}

extension IslandController {
    func handleShelfKey(_ chord: IslandKeyChord, actions: IslandActions, panel: IslandPanel) -> Bool {
        guard let shelf = model.openShelf, !model.isEditing else { return false }
        let size = layout.openSize
        let width = IslandLayout.expandedSize(for: .shelf, notch: layout.notch, openSize: size).width
        let row = ShelfRow(width: width - 2 * size.scale(IslandLayout.pageInset), size: size)
        guard let command = chord.shelfCommand(shelf, selection: model.shelfSelection, row: row) else { return false }
        switch command {
        case .select(let action): send(.shelfSelection(action))
        case .open(let item): actions.openShelfItem(item)
        case .preview(let item): panel.preview(item.url)
        case .copy(let items):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(items.map { $0.url as NSURL })
        case .remove(let items):
            send(.shelfSelection(.clear))
            actions.removeShelfItems(items.map(\.path))
        }
        return true
    }
}
