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

    /// The macro's rule that an equal value is not a change still holds.
    @Test func anEqualValueIsNotAChange() {
        let sample = Sample()
        sample.number = 5
        let reader = Reader { sample.number }
        let before = reader.reads
        sample.number = 5
        #expect(reader.reads == before)
        sample.number = 6
        #expect(reader.reads == before + 1)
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
