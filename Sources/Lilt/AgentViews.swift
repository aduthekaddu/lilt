import LiltCore
import SwiftUI

/// Compact trailing wing indicator for an AI coding agent: shows live diff counts when files
/// changed, an urgent amber dot while waiting for approval, a check when finished, or a quiet dot.
struct AgentCompactTrailing: View {
    let agent: AgentActivityContent

    var body: some View {
        switch agent.phase {
        case .waitingApproval, .waitingQuestion:
            HStack(spacing: 4) {
                if let approval = agent.pendingApproval, approval.queueCount > 1 {
                    Text("\(approval.queueCount)")
                        .font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(LiltStyle.accent(agent.accent))
                }
                Circle()
                    .fill(LiltStyle.accent(agent.accent))
                    .frame(width: 8, height: 8)
            }
        case .finished:
            if agent.diff.hasChanges {
                diffCompact
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LiltStyle.accent(agent.accent))
            }
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LiltStyle.accent(agent.accent))
        case .thinking, .working:
            if agent.diff.hasChanges {
                diffCompact
            } else {
                Circle()
                    .fill(LiltStyle.accent(agent.accent))
                    .frame(width: 7, height: 7)
            }
        }
    }

    private var diffCompact: some View {
        HStack(spacing: 3) {
            if agent.diff.added > 0 {
                Text("+\(agent.diff.added)")
                    .foregroundStyle(LiltStyle.charging)
            }
            if agent.diff.removed > 0 {
                Text("−\(agent.diff.removed)")
                    .foregroundStyle(LiltStyle.warning)
            }
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced)).monospacedDigit()
        .lineLimit(1)
    }
}

/// Expanded AI coding agent command card: project identity, live phase & diff stats,
/// active tool/command strip, and one-tap approval or terminal jump actions.
struct AgentExpanded: View {
    let activity: Activity
    let content: AgentActivityContent
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let accentColor = LiltStyle.accent(content.accent)
        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            // Top row: agent symbol, project + status, diff pill, and status badge.
            HStack(spacing: openSize.scale(10)) {
                SharedSlot(activity: activity, role: .symbol, stage: .expanded)
                    .background(
                        RoundedRectangle(cornerRadius: openSize.scale(11), style: .continuous)
                            .fill(accentColor.opacity(0.18))
                    )

                VStack(alignment: .leading, spacing: openSize.scale(2)) {
                    InPlaceSwap(key: content.project) {
                        Text(content.project)
                            .font(.system(size: openSize.scale(15), weight: .semibold))
                            .foregroundStyle(LiltStyle.primary)
                            .lineLimit(1)
                    }
                    .morphTitle(activity)

                    InPlaceSwap(key: subtitleLine) {
                        Text(subtitleLine)
                            .font(.system(size: openSize.scale(12), weight: .medium))
                            .foregroundStyle(LiltStyle.secondary)
                            .lineLimit(1)
                    }
                    .transition(.textReplace(motion ?? MotionSystem()))
                }

                Spacer(minLength: openSize.scale(6))

                VStack(alignment: .trailing, spacing: openSize.scale(3)) {
                    statusBadge(accentColor)
                    if content.diff.hasChanges {
                        diffBadge
                    }
                }
            }
            .frame(height: MorphMetrics.frame(.symbol, activity, .expanded, openSize).height)

            // Middle strip: current tool command, approval target, or latest file edit.
            HStack(spacing: openSize.scale(6)) {
                Image(systemName: detailSymbol)
                    .font(.system(size: openSize.scale(10.5), weight: .semibold))
                    .foregroundStyle(accentColor)
                    .accessibilityHidden(true)
                InPlaceSwap(key: detailText) {
                    Text(detailText)
                        .font(.system(size: openSize.scale(11.5), weight: .medium, design: .monospaced))
                        .foregroundStyle(LiltStyle.primary.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .transition(.textReplace(motion ?? MotionSystem()))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, openSize.scale(9))
            .frame(height: openSize.scale(26))
            .background(
                RoundedRectangle(cornerRadius: openSize.scale(8), style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )

            // Bottom action row: Allow / Always / Deny when waiting, or Open Terminal + Dismiss.
            HStack(spacing: openSize.scale(8)) {
                ForEach(activity.actions) { action in
                    ActionButton(activityID: activity.id, action: action)
                }
                Spacer(minLength: 0)
                if content.pendingApproval != nil {
                    Text(shortcutHint)
                        .font(.system(size: openSize.scale(10), weight: .medium, design: .monospaced))
                        .foregroundStyle(LiltStyle.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: openSize.scale(26))
        }
    }

    private var subtitleLine: String {
        "\(content.kind.displayName) · \(content.statusLine)"
    }

    private var detailSymbol: String {
        switch content.phase {
        case .waitingApproval: "hand.raised.fill"
        case .waitingQuestion: "questionmark.bubble.fill"
        case .finished: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        case .thinking, .working: "chevron.right"
        }
    }

    private var detailText: String {
        if let approval = content.pendingApproval {
            return approval.detail.isEmpty ? approval.tool : "\(approval.tool): \(approval.detail)"
        }
        if let detail = content.detailLine, !detail.isEmpty {
            return detail
        }
        if let last = content.recentSteps.last {
            return last.detail.isEmpty ? last.tool : "\(last.tool): \(last.detail)"
        }
        if let cwd = content.cwd, !cwd.isEmpty {
            return cwd
        }
        return content.statusLine
    }

    private var shortcutHint: String {
        let count = activity.actions.count
        guard count > 0 else { return "" }
        return (1...count).map(String.init).joined(separator: "·")
    }

    private func statusBadge(_ color: Color) -> some View {
        let label: String = {
            if let approval = content.pendingApproval, approval.queueCount > 1 {
                return "\(content.phase.badgeTitle) \(approval.queuePosition)/\(approval.queueCount)"
            }
            return content.phase.badgeTitle
        }()
        return Text(label)
            .font(.system(size: openSize.scale(10), weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, openSize.scale(7))
            .padding(.vertical, openSize.scale(2))
            .background(Capsule().fill(color.opacity(0.18)))
            .lineLimit(1)
    }

    private var diffBadge: some View {
        HStack(spacing: openSize.scale(4)) {
            if content.diff.added > 0 {
                Text("+\(content.diff.added)")
                    .foregroundStyle(LiltStyle.charging)
            }
            if content.diff.removed > 0 {
                Text("−\(content.diff.removed)")
                    .foregroundStyle(LiltStyle.warning)
            }
        }
        .font(.system(size: openSize.scale(10.5), weight: .semibold, design: .monospaced)).monospacedDigit()
        .lineLimit(1)
    }
}
