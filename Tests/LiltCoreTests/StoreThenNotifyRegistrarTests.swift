import Observation
import Testing
@testable import LiltCore

/// An observable with the registrar the island's state uses.
@MainActor @Observable
private final class Sample {
    @ObservationIgnored private let _$observationRegistrar = StoreThenNotifyRegistrar()
    var number = 0
    var names: [Int: String] = [:]
    var list: [Int] = []
    var other = 0
}

/// The macro's own registrar, so a test can see what this compiler does with an equal value.
@MainActor @Observable
private final class Plain {
    var number = 0
}

private struct StoredThenThrew: Error {}

/// Calls the registrar directly, so a mutation can store and then throw. The macro's setter never throws.
@MainActor
private final class ThrowBox: Observable {
    private let registrar = StoreThenNotifyRegistrar()
    private var stored = 0

    var number: Int {
        get {
            registrar.access(self, keyPath: \.number)
            return stored
        }
        set {
            registrar.withMutation(of: self, keyPath: \.number) { stored = newValue }
        }
    }

    func storeThenThrow(_ value: Int) throws {
        try registrar.withMutation(of: self, keyPath: \.number) {
            stored = value
            throw StoredThenThrew()
        }
    }
}

/// Stands in for a SwiftUI view: reads, subscribes to what it read, and when told of a change
/// reads again at once, inside the notification, as SwiftUI does when it renders there.
@MainActor
private final class Reader<Value> {
    private let read: @MainActor () -> Value
    private(set) var value: Value
    private(set) var reads = 0

    init(_ read: @escaping @MainActor () -> Value) {
        self.read = read
        value = read()
        subscribe()
    }

    private func subscribe() {
        reads += 1
        value = withObservationTracking { read() } onChange: { [weak self] in
            MainActor.assumeIsolated { self?.subscribe() }
        }
    }
}

@MainActor
@Suite("Store-then-notify registrar")
struct StoreThenNotifyRegistrarTests {
    @Test func anObserverToldOfAnAssignmentReadsTheNewValue() {
        let sample = Sample()
        let reader = Reader { sample.number }
        sample.number = 4
        #expect(reader.value == 4)
        sample.number = 9
        #expect(reader.value == 9)
    }

    /// In-place changes (`+=`, a subscript, a mutating method) take the property's modify accessor,
    /// which calls `willSet` before the change and `didSet` after it.
    @Test func anObserverToldOfAnInPlaceChangeReadsTheNewValue() {
        let sample = Sample()
        let number = Reader { sample.number }
        let names = Reader { sample.names[1] }
        let list = Reader { sample.list }
        sample.number += 3
        sample.names[1] = "one"
        sample.list.append(7)
        #expect(number.value == 3)
        #expect(names.value == "one")
        #expect(list.value == [7])
        sample.names[1] = nil
        #expect(names.value == nil)
    }

    /// A reader subscribes again while it is being told, after the change was announced; it must
    /// still hear of every later change.
    @Test func aReaderThatSubscribesWhileBeingToldHearsOfLaterChanges() {
        let sample = Sample()
        let reader = Reader { sample.number }
        for value in 1...20 {
            sample.number = value
            #expect(reader.value == value)
        }
        #expect(reader.reads == 21)
    }

    /// A change made while observers are being told of another (an `onChange` handler that starts
    /// an animation, say) is stored before anyone hears of either.
    @Test func aChangeMadeWhileObserversAreToldIsAlsoStoredFirst() {
        let sample = Sample()
        let both = Reader { (sample.number, sample.other) }
        let reaction = Reader { () -> Int in
            let number = sample.number
            if number == 1, sample.other == 0 { sample.other = 10 }
            return number
        }
        sample.number = 1
        #expect(reaction.value == 1)
        #expect(both.value == (1, 10))
    }

    /// Equal values notify only when this compiler's `@Observable` setter notifies.
    /// Swift 6.0's setter has no equality guard, so it notifies. Later Swift 6 setters skip an
    /// equal `Equatable` value before they call the registrar. The README allows Swift 6, so
    /// this follows a plain observable compiled with the same compiler.
    @Test func anEqualValueFollowsTheCompiler() {
        let plain = Plain()
        plain.number = 5
        let plainReader = Reader { plain.number }
        let plainBefore = plainReader.reads
        plain.number = 5
        let usual = plainReader.reads - plainBefore

        let sample = Sample()
        sample.number = 5
        let reader = Reader { sample.number }
        let before = reader.reads
        sample.number = 5
        #expect(reader.reads - before == usual)
        sample.number = 6
        #expect(reader.reads - before == usual + 1)
    }

    /// A mutation that stores the new value and then throws must still tell observers.
    @Test func aThrowAfterTheStoreStillNotifies() {
        let box = ThrowBox()
        let reader = Reader { box.number }
        #expect(throws: StoredThenThrew.self) {
            try box.storeThenThrow(4)
        }
        #expect(reader.value == 4)
        #expect(reader.reads == 2)
    }

    @Test func readersOfOtherPropertiesAreNotTold() {
        let sample = Sample()
        let reader = Reader { sample.other }
        let before = reader.reads
        sample.number = 1
        sample.names[2] = "two"
        #expect(reader.reads == before)
    }
}
