import LiltCore
import SwiftUI

/// What Lilt has, which of it is on, and where it stands: the pages, the tools on Home, and what pops up.
struct ToolboxSettings: View {
    @Bindable var preferences: Preferences
    /// Pip blinks in the preview only while someone can see it.
    let isOnScreen: Bool

    var body: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                ToolboxPreview(look: ToolboxPreview.Look(preferences, isOnScreen: isOnScreen))
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                Form {
                    pages(scroll)
                    home(scroll)
                    popUps
                }
            }
        }
    }

    private func pages(_ scroll: ScrollViewProxy) -> some View {
        Section {
            ReorderableRows(items: preferences.toolbox.pageList, movable: PageKind.all.count, motion: preferences.motion,
                            haptics: preferences.haptics, scroll: scroll, title: \.title, searchID: { if case .part(let part) = $0 { part.key } else { nil } }) { page, index in
                preferences.toolbox.move(page, to: index)
            } content: { page in
                let isOn = isOn(page), isHidden = preferences.toolbox.hidden.contains(page)
                PartLabel(title: page.title, detail: page.detail, symbol: page.symbol, color: page.color, isOn: isOn && !isHidden)
                Button { preferences.toolbox.setHidden(page, !isHidden) } label: {
                    Image(systemName: isHidden ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isHidden ? .primary : .tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!isOn)
                .help(isHidden ? "Show the page's button again" : "Hide the page's button")
                .accessibilityLabel(Text(isHidden ? "Show the \(page.title) page" : "Hide the \(page.title) page"))
                PartSwitch(title: page.title, isOn: binding(for: page))
            }
            if let note = preferences.calendarNote {
                Label(note, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            header("Pages", id: Toolbox.orderKey, reset: preferences.toolbox.order.isEmpty ? nil : "Use Automatic Order") { preferences.toolbox.forgetOrder() }
        } footer: {
            note(preferences.toolbox.order.isEmpty
                ? "The busiest page comes first and Home last. Drag a page to give every one its own place, here or by its button in the open island: hold it, then move it."
                : "Lilt opens on the first page unless something new came up. You can also move a page by its button in the open island: hold it, then drag.",
                 "The eye hides a page's button and leaves the rest of it alone. The switch turns all of it off, and nothing of it runs until you turn it on again.")
                .item(Toolbox.hiddenKey)
        }
    }

    private func home(_ scroll: ScrollViewProxy) -> some View {
        Section {
            ReorderableRows(items: preferences.toolbox.toolList, movable: preferences.toolbox.chosenTools.count, motion: preferences.motion,
                            haptics: preferences.haptics, scroll: scroll, title: \.title) { tool, index in
                preferences.toolbox.move(tool, to: index)
            } content: { tool in
                let isOnHome = preferences.toolbox.chosenTools.contains(tool), canUse = preferences.toolbox.canUse(tool)
                PartLabel(title: tool.title, detail: canUse ? tool.detail : "Turn on \(tool.part?.title ?? "") to use it",
                          symbol: tool.symbol, color: tool.color, isOn: isOnHome && canUse)
                PartSwitch(title: tool.title, isOn: Binding { isOnHome && canUse } set: { preferences.toolbox.set(tool, onHome: $0) })
                    .disabled(!canUse)
            }
        } header: {
            header("Tools on Home", id: Toolbox.toolsKey, reset: preferences.toolbox.chosenTools == HomeTool.atFirst ? nil : "Reset") {
                preferences.toolbox.forgetTools()
            }
        } footer: {
            note("The buttons under the greeting. When there are more than fit, the last ones show only their symbol.")
        }
    }

    private var popUps: some View {
        Section {
            ForEach(LiltPart.allCases.filter { !$0.hasPage }, id: \.self) { part in
                HStack(spacing: 10) {
                    PartLabel(title: part.title, detail: part.detail, symbol: part.symbol, color: part.color, isOn: preferences[part])
                    PartSwitch(title: part.title, isOn: $preferences[part])
                }
                .item(part.key)
            }
        } header: {
            Text("Pop-ups")
        } footer: {
            note("These show for a moment when something changes, and have no page of their own.")
        }
    }

    private func isOn(_ page: PageKind) -> Bool {
        if case .part(let part) = page { preferences[part] } else { true }
    }

    /// Nil for Home, which is always there.
    private func binding(for page: PageKind) -> Binding<Bool>? {
        if case .part(let part) = page { $preferences[part] } else { nil }
    }

    private func header(_ title: String, id: String, reset: String?, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).item(id)
            Spacer()
            if let reset { Button(reset, action: action).buttonStyle(.link).font(.callout) }
        }
    }

    private func note(_ paragraphs: String...) -> some View {
        Text(paragraphs.joined(separator: "\n\n")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A part's icon, its name, and what it is for.
private struct PartLabel: View {
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    let isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: symbol, color: color, size: 24).saturation(isOn ? 1 : 0).opacity(isOn ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(isOn ? .primary : .secondary)
                Text(detail).font(.system(size: 11)).foregroundStyle(isOn ? .secondary : .tertiary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
        }
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityElement(children: .combine)
    }
}

/// Every row's switch, or the room of one where there is nothing to turn off.
private struct PartSwitch: View {
    let title: String
    let isOn: Binding<Bool>?

    var body: some View {
        Toggle(title, isOn: isOn ?? .constant(true))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .opacity(isOn == nil ? 0 : 1)
            .disabled(isOn == nil)
            .accessibilityHidden(isOn == nil)
    }
}

extension LiltPart {
    var color: Color {
        switch self {
        case .nowPlaying: .pink
        case .timers: .orange
        case .agents: .indigo
        case .calendar: .red
        case .scripts: .green
        case .stayAwake: .brown
        case .shelf: .blue
        case .clipboard: .cyan
        case .mirror: .teal
        case .vitals: .purple
        case .battery: .green
        case .heat: .red
        case .drives: .gray
        case .audioOutput: .purple
        case .volume: .pink
        case .brightness: .yellow
        }
    }
}

extension PageKind {
    var color: Color {
        switch self {
        case .home: .teal
        case .part(let part): part.color
        }
    }
}

extension HomeTool {
    var color: Color {
        switch self {
        case .focus: .orange
        case .notes: .yellow
        case .stayAwake, .timers, .clipboard, .mirror, .settings: part?.color ?? .gray
        }
    }
}

// MARK: - Preview

/// An open island beside the switches, drawn by the island's own views. It has an island of its own that stands still:
/// no sources, no timers and no sound, and it goes with the page.
struct ToolboxPreview: View {
    /// What the preview shows of the user's settings.
    struct Look: Equatable {
        var toolbox: Toolbox
        var motion: MotionSystem
        var surface: SurfaceStyle
        var accent: ActivityColor?
        var ambientGlow: Bool
        var skin: CompanionSkin
        var showsCompanion: Bool

        @MainActor init(_ preferences: Preferences, isOnScreen: Bool) {
            toolbox = preferences.toolbox
            motion = preferences.motion
            surface = preferences.surface
            accent = preferences.fixedAccent
            ambientGlow = preferences.ambientGlow
            skin = CompanionSkin(rawValue: preferences.companionSkin) ?? .obsidian
            showsCompanion = preferences.showCompanion && isOnScreen
        }
    }

    let look: Look
    @LocalState private var island: PreviewIsland?

    var body: some View {
        ZStack(alignment: .top) {
            // This island is large, so of the shapes only what glass shows would be seen, and an edge.
            PreviewWallpaper(hasShapes: look.surface == .glass)
            if let island {
                IslandEnvironment(state: island.controller.state, actions: island.actions, artwork: island.artwork, companion: island.companion) { _ in }
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 166)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: look, initial: true) {
            if let island { island.show(look) } else { island = PreviewIsland(look) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Preview of the open island"))
        .accessibilityValue(Text((island?.controller.state.pages ?? []).map(\.title).joined(separator: ", ")))
        .accessibilityAddTraits(.isImage)
    }
}

/// The island in the preview. It has every page the user left on, as if all of them had something to show.
@MainActor
final class PreviewIsland {
    let controller: IslandController
    let actions = IslandActions()
    let artwork = ArtworkProvider()
    let companion = CompanionModel()

    init(_ look: ToolboxPreview.Look) {
        controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: Self.behavior(look), motion: look.motion)
        // Nobody clicks or points at it, and it never closes by itself.
        controller.watchClicks = { _ in nil }
        controller.after = { _, _ in }
        controller.send(.command(.expand))
        show(look)
    }

    func show(_ look: ToolboxPreview.Look) {
        controller.updateMotion(look.motion)
        controller.updateAppearance(surface: look.surface, accent: look.accent, ambientGlow: look.ambientGlow)
        controller.state.showsCompanion = look.showsCompanion
        companion.skin = look.skin

        let isHomeHidden = look.toolbox.hidden.contains(.home)
        // It leaves Home before Home goes: the page the island is on keeps its button.
        if isHomeHidden, let other = controller.model.pages.first(where: { page in Self.kind(of: page).map { !look.toolbox.hidden.contains(.part($0)) && look.toolbox.isOn($0) } ?? false }) {
            controller.send(.selectPage(other))
        }
        controller.send(.setBehavior(Self.behavior(look)))
        for (index, part) in LiltPart.allCases.filter({ $0.hasPage && look.toolbox.isOn($0) }).enumerated() where controller.model.activities[Self.id(of: part)] == nil {
            controller.send(.upsert(Self.sample(of: part, age: index), alert: false))
        }
        if !isHomeHidden {
            controller.send(.selectPage(.home))
        } else if case .expanded(.home, _, _) = controller.model.presentation, controller.model.pages.count > 1 {
            // Home stood in for a page that is there now.
            controller.send(.command(.collapse))
            controller.send(.command(.expand))
        }
        // It is about the pages, and their names need the room.
        controller.state.canShowDuo = false
    }

    /// Without an order of the user's own the pages stand as the list beside the preview has them.
    private static func behavior(_ look: ToolboxPreview.Look) -> IslandBehavior {
        var toolbox = look.toolbox
        toolbox.keepOrder()
        return IslandBehavior(haptics: false, toolbox: toolbox)
    }

    private static func id(of part: LiltPart) -> ActivityID { ActivityID(part.rawValue) }

    private static func kind(of page: ExpandedPage) -> LiltPart? {
        if case .activity(let id) = page { LiltPart(rawValue: id.rawValue) } else { nil }
    }

    private static func sample(of part: LiltPart, age: Int) -> Activity {
        Activity(id: id(of: part), source: part.sources[0], priority: .active,
                 content: .generic(GenericContent(title: part.title, subtitle: part.detail, symbol: part.symbol)),
                 startedAt: Date(timeIntervalSinceReferenceDate: -Double(age)))
    }
}
