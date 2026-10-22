import Observation

/// An observation registrar that tells observers about a change only once the new value is stored.
///
/// The standard registrar tells observers in `willSet`, before the new value is stored. SwiftUI can
/// update views inside that notification: when other changes are still waiting (a new cover, say) and
/// an `onChange` handler starts an animation (the cover turning over), the notification flushes them
/// and renders whatever views are invalid by then, in the order the observers happen to be called,
/// which differs from process to process. A view rendered there reads the old value, subscribes
/// again after the change was announced, and is never told of it, so it keeps the old value until the
/// property changes again. That is how the open Now Playing page stayed on the previous track, clock
/// and all, while its cover turned to the next one.
///
/// An `@Observable` class that declares one of these as its `_$observationRegistrar` gets it in
/// place of the macro's own, for assignments and in-place changes alike: every observer, and every
/// view rendered while one is being told, reads the stored value.
public struct StoreThenNotifyRegistrar: Sendable {
    private let registrar = ObservationRegistrar()

    public init() {}

    public func access<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
        registrar.access(subject, keyPath: keyPath)
    }

    /// Called before an in-place change. Observers hear of it in `didSet`, once it is stored.
    public func willSet<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {}

    /// Called after an in-place change, which is stored by now.
    public func didSet<Subject: Observable, Member>(_ subject: Subject, keyPath: KeyPath<Subject, Member>) {
        notify(subject, keyPath)
    }

    /// Stores the change, then tells observers.
    public func withMutation<Subject: Observable, Member, Result>(
        of subject: Subject, keyPath: KeyPath<Subject, Member>, _ mutation: () throws -> Result
    ) rethrows -> Result {
        let result = try mutation()
        notify(subject, keyPath)
        return result
    }

    private func notify<Subject: Observable, Member>(_ subject: Subject, _ keyPath: KeyPath<Subject, Member>) {
        registrar.willSet(subject, keyPath: keyPath)
        registrar.didSet(subject, keyPath: keyPath)
    }
}
