import Testing
@testable import LiltCore

@Suite("Output menu")
struct OutputMenuTests {
    private func device(_ id: UInt32, canBeDefault: Bool?, streams: Bool = true) -> OutputMenu.Candidate {
        OutputMenu.Candidate(id: id, canBeDefault: canBeDefault, hasOutputStreams: streams)
    }

    @Test func aDeviceThatCannotBeTheDefaultIsDropped() {
        let rows = OutputMenu.choosable([
            device(1, canBeDefault: true),
            device(2, canBeDefault: false),
            device(3, canBeDefault: true),
        ], current: 2)
        #expect(rows.map(\.id) == [1, 3])
        #expect(rows.allSatisfy { !$0.checked })
    }

    @Test func anUnreadableFlagKeepsTheDevice() {
        let rows = OutputMenu.choosable([
            device(1, canBeDefault: nil),
        ], current: nil)
        #expect(rows == [OutputMenu.Row(id: 1, checked: false)])
    }

    @Test func noOutputStreamsDropsIt() {
        let rows = OutputMenu.choosable([
            device(1, canBeDefault: true, streams: false),
            device(2, canBeDefault: nil, streams: false),
            device(3, canBeDefault: false, streams: false),
            device(4, canBeDefault: true),
        ], current: 1)
        #expect(rows == [OutputMenu.Row(id: 4, checked: false)])
    }

    @Test func theCurrentDeviceStaysChecked() {
        let rows = OutputMenu.choosable([
            device(1, canBeDefault: true),
            device(2, canBeDefault: nil),
            device(3, canBeDefault: true),
        ], current: 2)
        #expect(rows == [
            OutputMenu.Row(id: 1, checked: false),
            OutputMenu.Row(id: 2, checked: true),
            OutputMenu.Row(id: 3, checked: false),
        ])
    }

    @Test func theOrderIsKept() {
        let rows = OutputMenu.choosable([
            device(4, canBeDefault: true),
            device(9, canBeDefault: false),
            device(2, canBeDefault: nil),
            device(7, canBeDefault: true, streams: false),
            device(5, canBeDefault: true),
        ], current: 5)
        #expect(rows.map(\.id) == [4, 2, 5])
        #expect(rows.map(\.checked) == [false, false, true])
    }
}
