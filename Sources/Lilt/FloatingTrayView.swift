import AppKit
import LiltCore
import SwiftUI
import UniformTypeIdentifiers

/// The floating tray: a dark or Liquid Glass card with drop tiles, or the files just kept from it.
struct FloatingTrayView: View {
    let state: TrayState
    let drop: (TrayAction, [NSItemProvider]) -> Bool
    @LocalState private var anyTileTargeted = false

    private var accent: Color {
        state.accent.map { LiltStyle.accent($0) }
            ?? state.companionSkin.map { LiltStyle.accent($0.glowColor) }
            ?? LiltStyle.defaultAccent
    }

    var body: some View {
        let reduce = state.motion.reduceMotion
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            if state.kept.isEmpty {
                header("Drop files here", symbol: "tray.and.arrow.down.fill", pipMood: anyTileTargeted ? .swallowing : .curious)
                let cols = state.actions.count > 4 ? Self.threeColumns : Self.twoColumns
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(state.actions) { action in
                        TrayTile(action: action, status: state.status[action] ?? .idle, motion: state.motion, accent: accent,
                                 onTargeted: { targeted in anyTileTargeted = targeted }) { drop(action, $0) }
                    }
                }
            } else {
                header(state.keptOverflow > 0 ? "Kept, \(state.keptOverflow) more on the shelf" : "Kept on the shelf",
                       symbol: "tray.full.fill", pipMood: .celebrating)
                LazyVGrid(columns: Self.twoColumns, spacing: 8) {
                    ForEach(state.kept) { item in TrayFileTile(item: item) }
                }
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: FloatingTray.cardSize.width, height: FloatingTray.cardSize.height)
        .background {
            TrayBackdrop(shape: shape, usesGlass: state.usesGlass, ambientGlow: state.ambientGlow, accent: accent)
        }
        .overlay {
            ZStack {
                shape.strokeBorder(Color.white.opacity(state.usesGlass ? 0.14 : 0.10), lineWidth: 1)
                if state.ambientGlow {
                    LinearGradient(colors: [.clear, accent.opacity(0.32)], startPoint: .top, endPoint: .bottom)
                        .mask(shape.strokeBorder(lineWidth: 1))
                        .allowsHitTesting(false)
                }
            }
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(0.45), radius: 18, x: 0, y: 8)
        .scaleEffect(state.isShown || reduce ? 1 : 0.92)
        .opacity(state.isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .environment(\.islandMotion, state.motion)
    }

    private static let twoColumns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    private static let threeColumns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private func header(_ title: String, symbol: String, pipMood: CompanionMood) -> some View {
        HStack(spacing: 6) {
            if let skin = state.companionSkin {
                PipView(mood: pipMood, tint: skin.primaryColor, size: 18, isTiny: true)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            }
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(LiltStyle.secondary)
        .padding(.leading, 4)
        .frame(height: 20)
    }
}

private struct TrayBackdrop: View {
    let shape: RoundedRectangle
    let usesGlass: Bool
    let ambientGlow: Bool
    let accent: Color

    var body: some View {
        ZStack {
            if usesGlass, #available(macOS 26, *) {
                Color.clear
                    .glassEffect(.regular, in: shape)
                    .clipShape(shape)
                shape.fill(Color.black.opacity(0.42))
            } else {
                shape.fill(Color.black)
            }
            if ambientGlow {
                LinearGradient(colors: [.clear, accent.opacity(0.11)], startPoint: .top, endPoint: .bottom)
                    .mask(shape)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// One drop target. It brightens and grows a little while a drag is over it.
private struct TrayTile: View {
    let action: TrayAction
    let status: TrayState.Status
    let motion: MotionSystem
    let accent: Color
    var onTargeted: (Bool) -> Void = { _ in }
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
                case .done(let note):
                    Image(systemName: "checkmark").foregroundStyle(LiltStyle.charging)
                        .accessibilityValue(Text(note ?? "Done"))
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LiltStyle.warning)
                }
            }
            .font(.system(size: 19, weight: .semibold))
            .frame(height: 24)
            Text(caption)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(captionColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 4)
        }
        .foregroundStyle(LiltStyle.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 72)
        .background(shape.fill(Color.white.opacity(targeted ? 0.22 : 0.08)))
        .overlay(shape.strokeBorder(accent.opacity(targeted ? 0.92 : 0), lineWidth: 1.5))
        .magneticSurface(maxTilt: 6, maxShift: 2, cornerRadius: 14, spotlightOpacity: 0.14)
        .scaleEffect(targeted && !motion.reduceMotion ? 1.04 : 1)
        .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: targeted)
        .contentShape(shape)
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in drop(providers) }
        .onChange(of: targeted) { _, now in onTargeted(now) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(action.title))
        .accessibilityValue(Text(failure ?? ""))
        .accessibilityHint(Text("Drop files here"))
    }

    private var caption: String {
        switch status {
        case .failed(let reason): reason ?? action.title
        case .done(let note): note ?? action.title
        case .idle, .working: action.title
        }
    }

    private var captionColor: Color {
        switch status {
        case .failed: LiltStyle.warning
        case .done: LiltStyle.charging
        case .idle, .working: targeted ? LiltStyle.primary : LiltStyle.secondary
        }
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
            Image(nsImage: icon ?? item.kindIcon).resizable().interpolation(.high)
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
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
        .magneticSurface(maxTilt: 5, maxShift: 1.5, cornerRadius: 14, spotlightOpacity: 0.12)
        .task(id: item.path) {
            if let read = await FileIconCache.shared.icon(for: item.path) { icon = read }
        }
        .onDrag { ShelfDrag.provider(for: item) }
        .help(item.path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(item.name))
    }
}
