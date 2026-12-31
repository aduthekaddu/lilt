import AppKit
import LiltCore
import SwiftUI

struct AutomationSettings: View {
    private var cliPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/lilt").path }

    var body: some View {
        Form {
            Section("Live activities from scripts") {
                Text("Any script can show a live activity in the island with the `lilt` command. Lilt checks every request and runs no code from it.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(ShellLine.examples, id: \.text) { CommandRow(line: $0) }
            }
            Section {
                CommandRow(line: ShellLine.install(cliPath: cliPath))
            } header: {
                Text("Install the command").item("command")
            } footer: {
                Text("Paste it into Terminal; it asks for your password. The link points to Lilt where it is now, so move Lilt to Applications first.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A command and its copy button. The command wraps only between its parts (`ShellLine`), so an
/// option is never split from its value; a part too long for a line (a path) wraps within itself.
/// The button copies exactly the command shown.
private struct CommandRow: View {
    let line: ShellLine

    private static let font = Font.system(size: 11.5, design: .monospaced)
    /// The width of a space in that font, between parts on a line.
    private static let space = (" " as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)]).width

    var body: some View {
        HStack(alignment: .center) {
            CommandFlow(spacing: Self.space) {
                ForEach(Array(line.parts.enumerated()), id: \.offset) { _, part in
                    Text(part).font(Self.font)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(line.text))
            .accessibilityAddTraits(.isStaticText)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line.text, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy")
                .accessibilityLabel(Text("Copy \(line.text)"))
        }
    }
}

/// Lays parts out left to right, starting a new line only between parts. A part wider than a whole
/// line gets the line to itself and wraps within it.
private struct CommandFlow: Layout {
    let spacing: CGFloat
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = placed.map { $0.frame.maxX }.max() ?? 0
        let height = placed.map { $0.frame.maxY }.max() ?? 0
        return CGSize(width: proposal.width.map { $0.isFinite ? $0 : width } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrange(width: bounds.width, subviews: subviews).map({ ($0.index, $0.frame) }) {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(index: Int, frame: CGRect)] {
        var placed: [(index: Int, frame: CGRect)] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            var origin = x == 0 ? 0 : x + spacing
            if origin > 0, origin + size.width > width {
                y += lineHeight + lineSpacing
                lineHeight = 0
                origin = 0
            }
            placed.append((index, CGRect(x: origin, y: y, width: size.width, height: size.height)))
            x = origin + size.width
            lineHeight = max(lineHeight, size.height)
        }
        return placed
    }
}
