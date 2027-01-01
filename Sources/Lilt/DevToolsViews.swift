import AppKit
import LiltCore
import SwiftUI

/// The open Dev Tools drawer: active local development server ports and ~/.ssh/config quick-connect hosts.
/// Refreshed lazily on open by `DevToolsMonitor` with zero background polling when closed.
struct DevToolsExpanded: View {
    let width: Double
    let send: (IslandEvent) -> Void
    @Environment(\.devTools) private var monitor
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @LocalState private var query = ""
    @LocalState private var isSearching = false

    private var bodyHeight: CGFloat { openSize.scale(108) }
    private var tab: DevToolsTab { monitor?.selectedTab ?? .ports }
    private var ports: [LocalPortEntry] { monitor?.ports ?? [] }
    private var sshHosts: [SSHHostEntry] { monitor?.sshHosts ?? [] }
    private var filteredPorts: [LocalPortEntry] { ports.filter { $0.matches(query) } }
    private var filteredHosts: [SSHHostEntry] { sshHosts.filter { $0.matches(query) } }
    private var activeHasItems: Bool { tab == .ports ? !ports.isEmpty : !sshHosts.isEmpty }
    private var drawerTint: Color { accent ?? Color.mint }

    var body: some View {
        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            topBar
                .frame(height: openSize.scale(26))
            tray
                .frame(width: width, height: bodyHeight)
                .jumpsWithReduceMotion()
        }
        .onChange(of: tab) { endSearch() }
        .onDisappear { endSearch() }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: openSize.scale(6)) {
            tabSwitch
            if isSearching {
                searchBar
            } else {
                if activeHasItems {
                    Button {
                        isSearching = true
                        send(.editing(true))
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(IslandButtonStyle(size: 24))
                    .help(tab == .ports ? "Filter local ports" : "Filter SSH hosts")
                    .accessibilityLabel(tab == .ports ? "Filter local ports" : "Filter SSH hosts")
                }
                Spacer(minLength: 0)
                if let banner = monitor?.statusBanner {
                    statusChip(banner)
                        .transition(motion?.reduceMotion == true ? .identity : .opacity.combined(with: .scale(scale: 0.96)))
                }
                Button { monitor?.refreshNow() } label: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(monitor?.isRefreshing == true ? 0.55 : 1)
                }
                .buttonStyle(IslandButtonStyle(size: 24))
                .help("Refresh ports and SSH hosts")
                .accessibilityLabel("Refresh dev tools")
            }
        }
        .animation(motion?.reduceMotion == true ? nil : .easeOut(duration: 0.16), value: monitor?.statusBanner)
    }

    private var tabSwitch: some View {
        HStack(spacing: openSize.scale(2)) {
            tabPill(.ports, count: ports.count, showsLiveDot: !ports.isEmpty)
            tabPill(.ssh, count: sshHosts.count, showsLiveDot: false)
        }
        .background(alignment: tab == .ports ? .leading : .trailing) {
            GeometryReader { proxy in
                Capsule().fill(Color.white.opacity(0.18))
                    .frame(width: proxy.size.width / 2)
                    .frame(maxWidth: .infinity, alignment: tab == .ports ? .leading : .trailing)
            }
        }
        .padding(openSize.scale(2))
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .jumpsWithReduceMotion()
        .animation(shiftAnimation, value: tab)
        .fixedSize()
    }

    private var shiftAnimation: Animation? {
        guard motion?.reduceMotion != true else { return nil }
        let spring = (motion ?? MotionSystem()).spring(.shift)
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }

    private func tabPill(_ target: DevToolsTab, count: Int, showsLiveDot: Bool) -> some View {
        let isSelected = tab == target
        return Button { monitor?.selectTab(target) } label: {
            HStack(spacing: openSize.scale(4)) {
                if showsLiveDot {
                    Circle()
                        .fill(LiltStyle.charging)
                        .frame(width: openSize.scale(5), height: openSize.scale(5))
                        .accessibilityHidden(true)
                }
                Text(target.title)
                    .font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded))
                    .foregroundStyle(isSelected ? LiltStyle.primary : LiltStyle.secondary)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: openSize.scale(10), weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? LiltStyle.secondary : LiltStyle.tertiary)
                }
            }
            .frame(width: openSize.scale(74), height: openSize.scale(22))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0 ? "\(target.title), \(count)" : target.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var searchBar: some View {
        DevToolsSearchField(
            text: $query,
            placeholder: tab == .ports ? "Filter ports or processes" : "Filter SSH hosts",
            onSubmit: submitFirstMatch,
            onCancel: endSearch
        )
        .frame(maxWidth: .infinity, maxHeight: openSize.scale(16))
        .padding(.leading, openSize.scale(10))
        .overlay(alignment: .trailing) {
            Button(action: endSearch) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: openSize.scale(11)))
                    .foregroundStyle(LiltStyle.secondary)
                    .frame(width: openSize.scale(24), height: openSize.scale(24))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End filter")
        }
        .frame(height: openSize.scale(24))
        .background(Capsule().fill(Color.white.opacity(0.12)))
    }

    private func statusChip(_ banner: DevToolsMonitor.StatusBanner) -> some View {
        let color: Color = banner.kind == .success ? LiltStyle.charging : LiltStyle.timer
        return HStack(spacing: openSize.scale(4)) {
            Image(systemName: banner.kind == .success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: openSize.scale(10), weight: .semibold))
                .accessibilityHidden(true)
            Text(banner.text)
                .font(.system(size: openSize.scale(10.5), weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, openSize.scale(8))
        .frame(height: openSize.scale(22))
        .background(Capsule().fill(color.opacity(0.15)))
        .overlay(Capsule().strokeBorder(color.opacity(0.24), lineWidth: 0.5))
    }

    private func submitFirstMatch() {
        switch tab {
        case .ports:
            if let first = filteredPorts.first { monitor?.openInBrowser(first) }
        case .ssh:
            if let first = filteredHosts.first { monitor?.connectSSH(first) }
        }
    }

    private func endSearch() {
        guard isSearching || !query.isEmpty else { return }
        isSearching = false
        query = ""
        send(.editing(false))
    }

    // MARK: - Body Tray

    private var tray: some View {
        let corner = openSize.scale(12)
        return Group {
            if monitor?.hasLoaded == false, monitor?.isRefreshing == true {
                loadingState
            } else {
                switch tab {
                case .ports where filteredPorts.isEmpty:
                    emptyState(
                        symbol: query.isEmpty ? "network" : "magnifyingglass",
                        title: query.isEmpty ? "No local servers listening" : "No port matches",
                        detail: query.isEmpty ? "Start a localhost server and open this page to manage it." : "Try a port number or process name."
                    )
                case .ports:
                    portsList
                case .ssh where filteredHosts.isEmpty:
                    emptyState(
                        symbol: query.isEmpty ? "terminal" : "magnifyingglass",
                        title: query.isEmpty ? "No hosts in ~/.ssh/config" : "No SSH host matches",
                        detail: query.isEmpty ? "Add Host entries in ~/.ssh/config for one-click connect." : "Try an alias, username or hostname."
                    )
                case .ssh:
                    sshList
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    private var loadingState: some View {
        HStack(spacing: openSize.scale(8)) {
            ProgressView()
                .controlSize(.small)
                .tint(LiltStyle.secondary)
            Text("Scanning local servers…")
                .font(.system(size: openSize.scale(12), weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: openSize.scale(4)) {
            Image(systemName: symbol)
                .font(.system(size: openSize.scale(17), weight: .medium))
                .foregroundStyle(LiltStyle.tertiary)
                .frame(height: openSize.scale(24))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: openSize.scale(13), weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
            Text(detail)
                .font(.system(size: openSize.scale(11), weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, openSize.scale(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var portsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(Array(filteredPorts.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.06))
                            .frame(height: 0.5)
                            .padding(.horizontal, openSize.scale(10))
                    }
                    PortRow(
                        entry: entry,
                        isCopied: monitor?.copiedID == entry.id,
                        isStopping: monitor?.stoppingPIDs.contains(entry.pid) == true,
                        onOpen: { monitor?.openInBrowser(entry) },
                        onCopy: { monitor?.copyURL(entry) },
                        onStop: { monitor?.stopProcess(entry) }
                    )
                }
            }
            .padding(.vertical, openSize.scale(3))
        }
    }

    private var sshList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(Array(filteredHosts.enumerated()), id: \.element.id) { index, host in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.06))
                            .frame(height: 0.5)
                            .padding(.horizontal, openSize.scale(10))
                    }
                    SSHRow(
                        host: host,
                        tint: drawerTint,
                        isCopied: monitor?.copiedID == host.id,
                        onConnect: { monitor?.connectSSH(host) },
                        onCopy: { monitor?.copySSHCommand(host) }
                    )
                }
            }
            .padding(.vertical, openSize.scale(3))
        }
    }
}

// MARK: - Port Row

private struct PortRow: View {
    let entry: LocalPortEntry
    let isCopied: Bool
    let isStopping: Bool
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onStop: () -> Void
    @LocalState private var hovering = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        HStack(spacing: openSize.scale(8)) {
            Button(action: onOpen) {
                HStack(spacing: openSize.scale(8)) {
                    Circle()
                        .fill(isStopping ? LiltStyle.timer : LiltStyle.charging)
                        .frame(width: openSize.scale(6), height: openSize.scale(6))
                        .shadow(color: (isStopping ? LiltStyle.timer : LiltStyle.charging).opacity(0.45), radius: openSize.scale(3))
                        .accessibilityHidden(true)

                    Text(":\(entry.port)")
                        .font(.system(size: openSize.scale(11), weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(LiltStyle.primary)
                        .padding(.horizontal, openSize.scale(7))
                        .frame(height: openSize.scale(20))
                        .background(Capsule().fill(Color.white.opacity(0.11)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                        .fixedSize()

                    HStack(spacing: openSize.scale(5)) {
                        Text(entry.processName)
                            .font(.system(size: openSize.scale(12), weight: .semibold))
                            .foregroundStyle(LiltStyle.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("\(entry.serviceKind.label) · \(entry.bindLabel)")
                            .font(.system(size: openSize.scale(10.5), weight: .medium))
                            .foregroundStyle(LiltStyle.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(entry.urlString) in browser")
            .accessibilityLabel("Open \(entry.processName) on port \(entry.port)")

            HStack(spacing: openSize.scale(4)) {
                RowActionButton(
                    symbol: "arrow.up.right",
                    label: "Open port \(entry.port) in browser",
                    help: "Open \(entry.urlString)",
                    action: onOpen
                )
                RowActionButton(
                    symbol: isCopied ? "checkmark" : "doc.on.doc",
                    label: "Copy URL for port \(entry.port)",
                    help: "Copy \(entry.urlString)",
                    tint: isCopied ? LiltStyle.charging : nil,
                    action: onCopy
                )
                RowActionButton(
                    symbol: "stop.fill",
                    label: "Stop \(entry.processName) on port \(entry.port)",
                    help: "Stop \(entry.processName) (PID \(entry.pid))",
                    hoverTint: LiltStyle.warning,
                    isDisabled: isStopping,
                    action: onStop
                )
            }
        }
        .padding(.horizontal, openSize.scale(10))
        .frame(height: openSize.scale(34))
        .background(Color.white.opacity(hovering ? 0.065 : 0))
        .opacity(isStopping ? 0.6 : 1)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .onHover { hovering = $0 }
    }
}

// MARK: - SSH Row

private struct SSHRow: View {
    let host: SSHHostEntry
    let tint: Color
    let isCopied: Bool
    let onConnect: () -> Void
    let onCopy: () -> Void
    @LocalState private var hovering = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        HStack(spacing: openSize.scale(8)) {
            Button(action: onConnect) {
                HStack(spacing: openSize.scale(8)) {
                    ZStack {
                        RoundedRectangle(cornerRadius: openSize.scale(6), style: .continuous)
                            .fill(tint.opacity(0.16))
                        Image(systemName: "terminal")
                            .font(.system(size: openSize.scale(10.5), weight: .semibold))
                            .foregroundStyle(tint)
                    }
                    .frame(width: openSize.scale(22), height: openSize.scale(22))
                    .accessibilityHidden(true)

                    HStack(spacing: openSize.scale(6)) {
                        Text(host.alias)
                            .font(.system(size: openSize.scale(12), weight: .semibold))
                            .foregroundStyle(LiltStyle.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        if !host.subtitle.isEmpty {
                            Text(host.subtitle)
                                .font(.system(size: openSize.scale(10.5), weight: .medium, design: .monospaced))
                                .foregroundStyle(LiltStyle.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open ssh \(host.alias) in terminal")
            .accessibilityLabel("Connect to \(host.alias)")

            HStack(spacing: openSize.scale(5)) {
                RowActionButton(
                    symbol: isCopied ? "checkmark" : "doc.on.doc",
                    label: "Copy ssh \(host.alias)",
                    help: "Copy ssh \(host.alias)",
                    tint: isCopied ? LiltStyle.charging : nil,
                    action: onCopy
                )
                Button("Connect", action: onConnect)
                    .buttonStyle(CompactActionPillStyle(tint: tint))
                    .fixedSize()
                    .accessibilityLabel("Connect to \(host.alias) in terminal")
            }
        }
        .padding(.horizontal, openSize.scale(10))
        .frame(height: openSize.scale(34))
        .background(Color.white.opacity(hovering ? 0.065 : 0))
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .onHover { hovering = $0 }
    }
}

// MARK: - Row Controls

private struct RowActionButton: View {
    let symbol: String
    let label: String
    let help: String
    var tint: Color? = nil
    var hoverTint: Color? = nil
    var isDisabled = false
    let action: () -> Void
    @LocalState private var hovering = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let activeTint = tint ?? (hovering ? hoverTint : nil)
        let size = openSize.scale(22)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: openSize.scale(9.5), weight: .semibold))
                .foregroundStyle(activeTint ?? (hovering ? LiltStyle.primary : LiltStyle.secondary))
                .frame(width: size, height: size)
                .background(Circle().fill((activeTint ?? Color.white).opacity(hovering ? 0.20 : (tint != nil ? 0.16 : 0.09))))
                .overlay(Circle().strokeBorder((activeTint ?? Color.white).opacity(hovering || tint != nil ? 0.22 : 0), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel(label)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .onHover { hovering = $0 }
    }
}

private struct CompactActionPillStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, tint: tint)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        @LocalState private var hovering = false
        @Environment(\.islandOpenSize) private var openSize
        @Environment(\.islandMotion) private var motion

        var body: some View {
            configuration.label
                .font(.system(size: openSize.scale(10.5), weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.horizontal, openSize.scale(9))
                .frame(height: openSize.scale(22))
                .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.28 : (hovering ? 0.24 : 0.16))))
                .overlay(Capsule().strokeBorder(tint.opacity(hovering ? 0.34 : 0.22), lineWidth: 0.6))
                .contentShape(Capsule())
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.94))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// Non-activating single-line filter field for Dev Tools ports and SSH hosts.
private struct DevToolsSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> FocusField {
        let field = FocusField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: context.environment.islandOpenSize.scale(11.5), weight: .medium)
        field.textColor = NSColor(LiltStyle.primary)
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: FocusField, context: Context) {
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onCancel = onCancel
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(placeholder)
        }
        if field.stringValue != text { field.stringValue = text }
    }

    final class FocusField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var onSubmit: () -> Void = {}
        var onCancel: () -> Void = {}

        init(text: Binding<String>) {
            _text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField {
                text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)): onCancel()
            case #selector(NSResponder.insertNewline(_:)): onSubmit()
            default: return false
            }
            return true
        }
    }
}
