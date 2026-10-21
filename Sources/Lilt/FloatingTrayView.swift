import AppKit
import LiltCore
import SwiftUI
import UniformTypeIdentifiers

/// The floating tray: a dark card with drop tiles, or the files just kept from it.
struct FloatingTrayView: View {
    let state: TrayState
    let drop: (TrayAction, [NSItemProvider]) -> Bool

    var body: some View {
        let reduce = state.motion.reduceMotion
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            if state.kept.isEmpty {
                header("Drop files here", symbol: "tray.and.arrow.down.fill")
                LazyVGrid(columns: Self.columns, spacing: 8) {
                    ForEach(state.actions) { action in
                        TrayTile(action: action, status: state.status[action] ?? .idle, motion: state.motion) { drop(action, $0) }
                    }
                }
            } else {
                header(state.keptOverflow > 0 ? "Kept, \(state.keptOverflow) more on the shelf" : "Kept on the shelf",
                       symbol: "tray.full.fill")
                LazyVGrid(columns: Self.columns, spacing: 8) {
                    ForEach(state.kept) { item in TrayFileTile(item: item) }
                }
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: FloatingTray.cardSize.width, height: FloatingTray.cardSize.height)
        .background(shape.fill(Color.black))
        .overlay(shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.45), radius: 18, x: 0, y: 8)
        .scaleEffect(state.isShown || reduce ? 1 : 0.92)
        .opacity(state.isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private static let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private func header(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(LiltStyle.secondary)
        .padding(.leading, 4)
        .frame(height: 20)
    }
}

/// One drop target. It brightens and grows a little while a drag is over it.
private struct TrayTile: View {
    let action: TrayAction
    let status: TrayState.Status
    let motion: MotionSystem
    let drop: ([NSItemProvider]) -> Bool
    @LocalState private var targeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let micro = motion.spring(.micro)
        VStack(spacing: 6) {
            ZStack {
                switch status {
                case .idle:
                    Image(systemName: action.symbol)
                case .working:
                    ProgressView().controlSize(.small)
                case .done:
                    Image(systemName: "checkmark").foregroundStyle(LiltStyle.charging)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LiltStyle.warning)
                }
            }
            .font(.system(size: 19, weight: .semibold))
            .frame(height: 24)
            Text(failure ?? action.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(failure != nil ? LiltStyle.warning : (targeted ? LiltStyle.primary : LiltStyle.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 4)
        }
        .foregroundStyle(LiltStyle.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 72)
        .background(shape.fill(Color.white.opacity(targeted ? 0.2 : 0.07)))
        .overlay(shape.strokeBorder(LiltStyle.defaultAccent.opacity(targeted ? 0.9 : 0), lineWidth: 1.5))
        .scaleEffect(targeted && !motion.reduceMotion ? 1.04 : 1)
        .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: targeted)
        .contentShape(shape)
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in drop(providers) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(action.title))
        .accessibilityValue(Text(failure ?? ""))
        .accessibilityHint(Text("Drop files here"))
    }

    private var failure: String? {
        if case .failed(let reason) = status { return reason }
        return nil
    }
}

/// A file kept from the tray. Drag it out to use it again.
private struct TrayFileTile: View {
    let item: ShelfItem
    @LocalState private var icon: NSImage?

    init(item: ShelfItem) {
        self.item = item
        _icon = LocalState(initialValue: FileIconCache.shared.cached(item.path))
    }

    var body: some View {
        VStack(spacing: 4) {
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
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 72)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
        .task(id: item.path) { icon = await FileIconCache.shared.icon(for: item.path) }
        .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: item.path)) ?? NSItemProvider() }
        .help(item.path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(item.name))
    }
}
