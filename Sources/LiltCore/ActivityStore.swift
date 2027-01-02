import Foundation

/// The set of live activities, ranked by priority and then by start time (newest first).
/// Updating an activity keeps its start time, so a busy source cannot reorder the island.
public struct ActivityStore: Equatable, Sendable {
    private var byID: [ActivityID: Activity] = [:]
    /// The activities that float outside the island (`PieceMotion`), also ones that are not live now but keep their place.
    public private(set) var loose: Set<ActivityID> = []

    public init(_ activities: [Activity] = []) {
        for activity in activities { byID[activity.id] = activity }
    }

    public var isEmpty: Bool { byID.isEmpty }
    public var count: Int { byID.count }

    public subscript(id: ActivityID) -> Activity? { byID[id] }

    /// Inserts or replaces an activity, preserving the original start time on replace.
    /// Returns the stored value and the previous one, if any.
    @discardableResult
    public mutating func upsert(_ activity: Activity) -> (stored: Activity, previous: Activity?) {
        let previous = byID[activity.id]
        var stored = activity
        if let previous { stored.startedAt = previous.startedAt }
        byID[activity.id] = stored
        return (stored, previous)
    }

    @discardableResult
    public mutating func remove(_ id: ActivityID) -> Activity? {
        byID.removeValue(forKey: id)
    }

    mutating func release(_ id: ActivityID) { loose.insert(id) }
    mutating func house(_ id: ActivityID) { loose.remove(id) }

    /// The ranked activities that are in the island. One that floats is not there as well.
    public var housed: [Activity] { loose.isEmpty ? ranked : ranked.filter { !loose.contains($0.id) } }

    /// Whether it is live and in the island.
    func houses(_ id: ActivityID) -> Bool { byID[id] != nil && !loose.contains(id) }

    /// All of them, wherever they are.
    public var ranked: [Activity] {
        byID.values.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return a.id.rawValue < b.id.rawValue
        }
    }

    /// The highest-ranked activity the closed island may show.
    public var primary: Activity? { housed.first(where: \.showsWhenClosed) }

    /// The highest-ranked one other than `shown`: the one beside it in the closed island.
    public func next(to shown: ActivityID) -> Activity? { housed.first { $0.id != shown && $0.showsWhenClosed } }

    /// The highest-ranked activity other than `first` and `second`, shown in the left bubble when three run.
    public func third(besides first: ActivityID, and second: ActivityID) -> Activity? {
        housed.first { $0.id != first && $0.id != second && $0.showsWhenClosed }
    }

    /// Top two distinct live activities suitable for Duo split view, preferring visible closed-island activities.
    public var duoPair: (primary: Activity, secondary: Activity)? {
        // A pop-up of the devices is there for a moment only, and their page is too wide for a half.
        let visible = housed.filter { if case .devices = $0.content { false } else { $0.showsWhenClosed } }
        if visible.count >= 2 { return (visible[0], visible[1]) }
        let eligible = housed.filter { activity in
            switch activity.content {
            case .shelf(let shelf): return !shelf.isEmpty
            case .devices: return false
            case .timer(let timer): return !timer.isStopped
            // They are there for as long as their setting is on, so they would make a pair with anything.
            case .clipboard, .vitals: return false
            case .nowPlaying, .battery, .generic, .agents, .files: return true
            }
        }
        guard eligible.count >= 2 else { return nil }
        return (eligible[0], eligible[1])
    }
}
