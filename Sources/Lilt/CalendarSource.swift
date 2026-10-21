import AppKit
import EventKit
import LiltCore

/// Upcoming calendar events, opt-in. It reads the calendar only while the user has it on and
/// has granted access, and asks for access only when the user turns it on. It looks again when
/// EventKit reports a change, after the Mac wakes or the clock changes, and otherwise only at the
/// moments `UpcomingEvents` names (never sooner than a minute apart).
@MainActor
final class CalendarSource: ActivitySource, ActionHandling {
    static let source = "calendar"

    enum Access: Equatable {
        case granted, notDetermined, denied
        /// The app bundle has no calendar usage description (a bare `swift run` build); asking would crash.
        case unavailable
    }

    private var host: ActivityHost?
    private var store: EKEventStore?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var refreshWork: DispatchWorkItem?
    private var shown: [ActivityID: UpcomingEvents.Phase] = [:]
    private var links: [ActivityID: URL] = [:]
    /// Events the user closed; they stay closed until they leave on their own.
    private var dismissed: Set<ActivityID> = []
    private(set) var isRunning = false
    /// Cleared by `stop`, so an answer to an access request that arrives after the user turned
    /// the setting off starts nothing.
    private var isWanted = false

    func start(_ host: ActivityHost) {
        self.host = host
    }

    func stop() {
        isWanted = false
        isRunning = false
        refreshWork?.cancel()
        refreshWork = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        for id in shown.keys { host?.end(id) }
        shown.removeAll()
        links.removeAll()
        dismissed.removeAll()
        store = nil
    }

    static var access: Access {
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else { return .unavailable }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted, .writeOnly: return .denied
        @unknown default: return .denied
        }
    }

    /// Starts reading the calendar if access was granted. With `mayAsk`, which only the user
    /// turning the setting on passes, it first asks for access; `completion` reports the outcome.
    func enable(mayAsk: Bool, completion: @escaping (Access) -> Void = { _ in }) {
        isWanted = true
        let access = Self.access
        switch access {
        case .granted:
            begin()
            completion(.granted)
        case .notDetermined where mayAsk:
            let store = EKEventStore()
            self.store = store
            store.requestFullAccessToEvents { granted, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.isWanted else { return }
                        if granted { self.begin() } else { self.store = nil }
                        completion(granted ? .granted : .denied)
                    }
                }
            }
        default:
            completion(access)
        }
    }

    func perform(_ action: String, on id: ActivityID) {
        guard action == UpcomingEvents.joinAction.id, let url = links[id] else { return }
        NSWorkspace.shared.open(url)
    }

    func dismiss(_ id: ActivityID) {
        dismissed.insert(id)
        shown[id] = nil
        host?.end(id)
    }

    private func begin() {
        guard isWanted, !isRunning else { return }
        isRunning = true
        if store == nil { store = EKEventStore() }
        let changes: [(NotificationCenter, Notification.Name)] = [
            (NotificationCenter.default, .EKEventStoreChanged),
            (NotificationCenter.default, .NSSystemClockDidChange),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        ]
        for (center, name) in changes {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh(after: 1) }
            }
            observers.append((center, observer))
        }
        refresh()
    }

    /// Coalesces bursts (a sync delivers many change notifications) into one look.
    private func scheduleRefresh(after delay: TimeInterval) {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        refreshWork = work
        // Wall-clock time, so a refresh due during sleep runs at wake rather than later.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: work)
    }

    private func refresh() {
        guard isRunning, let store else { return }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-UpcomingEvents.linger),
                                                 end: now.addingTimeInterval(UpcomingEvents.window), calendars: nil)
        let events = store.events(matching: predicate).map(Self.facts)
        var live: Set<ActivityID> = []
        for event in events {
            let id = UpcomingEvents.activityID(for: event)
            guard let phase = UpcomingEvents.phase(of: event, at: now) else { continue }
            live.insert(id)
            guard !dismissed.contains(id), let activity = UpcomingEvents.activity(for: event, phase: phase, now: now) else { continue }
            // Peek when the event first appears and again when it starts; quieter updates otherwise.
            let alert = shown[id] != phase
            shown[id] = phase
            links[id] = event.link?.url
            host?.upsert(activity, alert: alert)
        }
        for id in Set(shown.keys).subtracting(live) {
            shown[id] = nil
            host?.end(id)
        }
        links = links.filter { live.contains($0.key) }
        dismissed.formIntersection(live)
        scheduleRefresh(after: UpcomingEvents.nextRefresh(in: events, after: now).timeIntervalSince(now))
    }

    private static func facts(_ event: EKEvent) -> CalendarEventFacts {
        let start: Date? = event.startDate
        let occurrence = start.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
        let declined = event.status == .canceled
            || event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true
        let link = VideoCallLink.find(in: [event.url?.absoluteString, event.location, event.notes])
        return CalendarEventFacts(id: "\(event.calendarItemIdentifier)@\(occurrence)", title: event.title ?? "",
                                  start: start, isAllDay: event.isAllDay, isDeclined: declined,
                                  calendarTitle: event.calendar?.title, color: color(event.calendar?.cgColor), link: link)
    }

    private static func color(_ cgColor: CGColor?) -> ActivityColor? {
        guard let cgColor, let rgb = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB) else { return nil }
        return ActivityColor(red: Double(rgb.redComponent), green: Double(rgb.greenComponent), blue: Double(rgb.blueComponent))
    }
}
