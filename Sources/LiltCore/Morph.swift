import Foundation

// The data behind the content morph: which elements an activity shares between presentations,
// how large each may be, and which of them the island draws. Views live in the app's Morph.swift.

/// An element that appears in more than one presentation of an activity.
public enum MorphRole: String, Hashable, Sendable, CaseIterable {
    case artwork, bars, ring, remaining, symbol, title, picture

    /// The elements of a template that are drawn once and travel between presentations.
    public static func travelling(for template: ActivityContent.Template) -> [MorphRole] {
        switch template {
        case .nowPlaying: [.artwork, .bars]
        case .timer: [.ring, .remaining]
        case .battery, .generic, .agents: [.symbol]
        case .devices: []
        case .files: [.picture]
        case .shelf, .clipboard, .vitals: []
        }
    }

    /// Templates whose peek and open island show the same title.
    public static func titleTravels(for template: ActivityContent.Template) -> Bool {
        switch template {
        case .devices: false
        case .nowPlaying, .generic: true
        case .timer, .battery, .shelf, .agents, .clipboard, .files, .vitals: false
        }
    }
}

/// How an activity is on screen. A peek keeps the compact wings exactly as they are, so it has
/// no stage of its own.
public enum MorphStage: String, Hashable, Sendable, CaseIterable {
    case compact, expanded
}

/// Matched-geometry key: one per element of one activity, so two activities never share one.
/// It does not include the stage, so the compact and open places of an element match.
public struct MorphID: Hashable, Sendable {
    public let activity: ActivityID
    public let role: MorphRole

    public init(activity: ActivityID, role: MorphRole) {
        self.activity = activity
        self.role = role
    }
}

/// A place a presentation has laid out for a shared element.
public struct MorphAnchor: Hashable, Sendable {
    public let id: MorphID
    public let stage: MorphStage

    public init(_ id: MorphID, stage: MorphStage) {
        self.id = id
        self.stage = stage
    }
}

/// Which anchor each shared element follows. Exactly one anchor per element is the source: the
/// one laid out by the last presentation actually rendered that has an anchor for it. While that
/// presentation fades out, its anchor stays the source of an element with no counterpart, until the
/// element's removal has finished.
///
/// It learns only from presentations that are rendered: the content view calls `rendered` as it
/// lays a presentation out, in that update and its transaction. A presentation the model passed
/// through between two frames is never laid out and never becomes a source, so a source is always
/// an anchor that mounted, and a hand-over to the incoming presentation's anchor happens in the
/// update that mounts it, on the transition's spring. An interruption hands the source back.
public struct MorphSources: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var stage: MorphStage
        /// When the anchor's presentation left the screen; nil while it is on screen.
        var leftAt: Date?
    }

    private(set) var entries: [MorphID: Entry] = [:]

    public init() {}

    /// `presentation` is being laid out. Anchors of presentations that stopped being rendered at
    /// least `removal` ago are forgotten: their fade and their elements' removal have finished.
    /// Rendering the same presentation again changes nothing. `beside` are the pages that slide
    /// through the open island with it; no two of them show the same activity.
    public mutating func rendered(_ presentation: Presentation, beside: [Presentation] = [], at now: Date, removal: TimeInterval) {
        entries = entries.filter { _, entry in entry.leftAt.map { now.timeIntervalSince($0) < removal } ?? true }
        for id in entries.keys where entries[id]?.leftAt == nil { entries[id]?.leftAt = now }
        for anchor in ([presentation] + beside).flatMap(\.morphAnchors) { entries[anchor.id] = Entry(stage: anchor.stage, leftAt: nil) }
    }

    public func isSource(_ anchor: MorphAnchor) -> Bool {
        entries[anchor.id]?.stage == anchor.stage
    }
}

extension Presentation {
    /// The anchors this presentation's views lay out for shared elements.
    public var morphAnchors: Set<MorphAnchor> {
        guard let subject = morphSubject else { return [] }
        return Set(MorphRole.travelling(for: subject.activity.content.template)
            .map { MorphAnchor(MorphID(activity: subject.activity.id, role: $0), stage: subject.stage) })
    }

    /// The activity whose shared elements are on screen, and in which stage.
    public var morphSubject: (activity: Activity, stage: MorphStage)? {
        switch self {
        case .compact(let primary, _, _): (primary, .compact)
        case .peek(let activity, _, _): (activity, .compact)
        case .expanded(page: .activity, activity: let activity?, _): (activity, .expanded)
        default: nil
        }
    }

    /// The shared elements to draw: those of the subject whose anchor the current presentation
    /// has laid out. An element without an anchor is not drawn, so it can never float free; an
    /// anchor left by a presentation on its way out (another stage) does not count.
    public func morphElements(anchors: Set<MorphAnchor>) -> [MorphID] {
        guard let subject = morphSubject else { return [] }
        return MorphRole.travelling(for: subject.activity.content.template)
            .map { MorphID(activity: subject.activity.id, role: $0) }
            .filter { anchors.contains(MorphAnchor($0, stage: subject.stage)) }
    }
}

/// The frame of each shared element in each stage, in points. Anchors lay out at most this
/// large and the drawn element always has exactly this frame, centred on its anchor, so a
/// shared element can never grow past its place, whatever its anchor does. In the open island it
/// scales with the open size like the rest of the page.
public enum MorphMetrics {
    public static func size(_ role: MorphRole, template: ActivityContent.Template, stage: MorphStage,
                            openSize: OpenSize = .standard) -> (width: Double, height: Double) {
        let size = standardSize(role, template: template, stage: stage)
        return stage == .expanded ? (openSize.scale(size.width), openSize.scale(size.height)) : size
    }

    private static func standardSize(_ role: MorphRole, template: ActivityContent.Template, stage: MorphStage) -> (width: Double, height: Double) {
        let expanded = stage == .expanded
        switch role {
        case .artwork: return expanded ? (56, 56) : (20, 20)
        case .bars: return expanded ? (20, 16) : (18, 14)
        case .ring: return expanded ? (52, 52) : (16, 16)
        // The compact frame is the timer wing's content width; the open one has room for "23:59:59"
        // at 30 pt. Text is centred on its anchor, so a longer time overflows evenly, as it always has.
        case .remaining: return expanded ? (136, 36) : (50, 16)
        case .symbol:
            if template == .battery { return expanded ? (52, 28) : (24, 12) }
            return expanded ? (40, 40) : (22, 22)
        case .picture: return expanded ? (150, 110) : (20, 20)
        // Titles are text in the layout's own frames, not drawn by the morph layer.
        case .title: return (0, 0)
        }
    }
}
