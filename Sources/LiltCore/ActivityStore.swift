import Foundation

/// The set of live activities, ranked by priority and then by start time (newest first).
/// Updating an activity keeps its start time, so a busy source cannot reorder the island.
public struct ActivityStore: Equatable, Sendable {
    private var byID: [ActivityID: Activity] = [:]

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

    public var ranked: [Activity] {
        byID.values.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return a.id.rawValue < b.id.rawValue
        }
    }

    /// The highest-ranked activity the closed island may show.
    public var primary: Activity? { ranked.first(where: \.showsWhenClosed) }

    /// The highest-ranked one other than `shown`: the one beside it in the closed island.
    public func next(to shown: ActivityID) -> Activity? { ranked.first { $0.id != shown && $0.showsWhenClosed } }

    /// The highest-ranked activity other than `first` and `second`, shown in the left bubble when three run.
    public func third(besides first: ActivityID, and second: ActivityID) -> Activity? {
        ranked.first { $0.id != first && $0.id != second && $0.showsWhenClosed }
    }

    /// Top two distinct live activities suitable for Duo split view, preferring visible closed-island activities.
    public var duoPair: (primary: Activity, secondary: Activity)? {
        let visible = ranked.filter(\.showsWhenClosed)
        if visible.count >= 2 { return (visible[0], visible[1]) }
        let eligible = ranked.filter { activity in
            switch activity.content {
            case .shelf(let shelf): return !shelf.isEmpty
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
