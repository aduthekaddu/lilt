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
/// An `@Observable` type that declares one of these as `_$observationRegistrar` gets it in
/// place of the registrar the macro would generate, for assignments and in-place changes.
/// Current Swift 6 compilers do that when the property has this name. That is observed
/// macro behaviour, not a documented extension point. The island declares it on the two
/// objects its views read while a notification is delivered. Other observables keep the
/// registrar the macro generates.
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

    /// Runs the mutation, then tells observers. A throw after the value is stored still
    /// reaches them. A throw before any write reaches them too, and they read the value
    /// that was already there.
    public func withMutation<Subject: Observable, Member, Result>(
        of subject: Subject, keyPath: KeyPath<Subject, Member>, _ mutation: () throws -> Result
    ) rethrows -> Result {
        defer { notify(subject, keyPath) }
        return try mutation()
    }

    private func notify<Subject: Observable, Member>(_ subject: Subject, _ keyPath: KeyPath<Subject, Member>) {
        registrar.willSet(subject, keyPath: keyPath)
        registrar.didSet(subject, keyPath: keyPath)
    }
}
