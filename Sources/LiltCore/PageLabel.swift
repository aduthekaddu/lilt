import Foundation

/// How the open island names a page: a title and an SF Symbol. The header names the page on
/// screen with it, and the page buttons, their tooltips, VoiceOver and the More pages menu name
/// every page with it, so a page is called the same thing everywhere.
///
/// The rule: an activity's page is named by the activity's own title (a generic activity's title,
/// whatever else it shows: a subtitle, progress or a countdown; a timer's label), and a built-in
/// page by what it is (Now Playing, Battery, Shelf, Home).
public struct PageLabel: Equatable, Sendable {
    public let page: ExpandedPage
    public let title: String
    public let symbol: String
    /// Its place in the user's order. Nil for one that has none: a drive's page, or Duo, which shows two.
    public let kind: PageKind?

    public init(page: ExpandedPage, activity: Activity?) {
        self.page = page
        kind = switch page {
        case .home: .home
        case .duo: nil
        default: activity?.part.flatMap { $0.hasPage ? .part($0) : nil }
        }
        if case .duo = page {
            title = "Duo"
            symbol = "rectangle.split.2x1"
            return
        }
        if page == .dropZone {
            // Files are being dragged over the island: it is the shelf's drop zone.
            title = "Shelf"
            symbol = "tray.and.arrow.down.fill"
            return
        }
        if page == .line {
            title = "Quick Line"
            symbol = "character.cursor.ibeam"
            return
        }
        switch activity?.content {
        case nil:
            title = "Home"
            symbol = "house.fill"
        case .nowPlaying:
            title = "Now Playing"
            symbol = "music.note"
        case .timer(let timer):
            title = timer.label.isEmpty ? "Timer" : timer.label
            symbol = timer.symbol
        case .battery(let battery):
            title = "Battery"
            symbol = battery.isCharging ? "bolt.fill" : "battery.75percent"
        case .generic(let generic):
            title = generic.title
            symbol = generic.symbol
        case .agents(let board):
            title = board.front.key.agent.displayName
            symbol = "terminal.fill"
        case .shelf:
            title = "Shelf"
            symbol = "tray.full.fill"
        case .clipboard(let clip):
            title = clip.mode == .scratchpad ? "Notes" : "Clipboard"
            symbol = clip.mode == .scratchpad ? "note.text" : "doc.on.clipboard.fill"
        case .files(let work):
            title = work.kind.shortTitle
            symbol = work.symbol
        case .vitals:
            title = "Vitals"
            symbol = "waveform.path.ecg"
        case .liltlet(let liltlet):
            // What the user switched on, whatever its card says.
            title = liltlet.manifest.name
            symbol = liltlet.manifest.symbol
        }
    }

    /// Every page the open island can show, in the page buttons' order.
    public static func labels(for model: IslandModel) -> [PageLabel] {
        model.pages.map { page in
            if case .activity(let id) = page { return PageLabel(page: page, activity: model.shown(id)) }
            return PageLabel(page: page, activity: nil)
        }
    }
}
