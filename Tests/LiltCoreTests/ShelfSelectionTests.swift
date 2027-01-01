import Foundation
import Testing
import LiltCore

struct ShelfSelectionTests {
    let items = (1...7).map { ShelfItem(path: "/\($0)", name: String($0), isDirectory: false) }
    let row = ShelfRow(width: 386, tile: 64, gap: 8)

    @Test func aGroupFollowsShelfOrderAcrossPagesAndAnUnselectedTileTravelsAlone() {
        var selection = ShelfSelection()
        selection.apply(.toggle("/6"), to: items)
        selection.apply(.toggle("/5"), to: items)
        selection.apply(.toggle("/5"), to: items)
        selection.apply(.turn(1), to: items)
        selection.apply(.extend("/2"), to: items)
        #expect(selection.pickup(items, dragging: items[2]) == Array(items[1...5]))
        #expect(selection.pickup(items, dragging: items[0]) == [items[0]])
        selection.apply(.clear, to: items)
        #expect(selection.pickup(items).isEmpty)
    }

    @Test func arrowsCrossPagesAndCopySkipsUnavailableFiles() {
        var selection = ShelfSelection()
        var files = items
        files[3].isAvailable = false
        func command(_ code: UInt16, command: Bool = false) -> ShelfCommand? {
            IslandKeyChord(code: code, command: command).shelfCommand(ShelfContent(items: files), selection: selection, row: row)
        }
        selection.apply(.move(forward: true, row: row), to: files)
        #expect(selection.focus == "/4")
        #expect(command(49) == nil)
        selection.apply(.move(forward: false, row: row), to: files)
        #expect(selection.turned == 1)
        #expect(command(49) == .preview(items[2]))
        #expect(command(36) == .open(items[2]))
        #expect(command(8, command: true) == .copy([items[2]]))
        selection.apply(.all, to: files)
        #expect(command(8, command: true) == .copy(files.filter(\.isAvailable)))
        #expect(command(51) == .remove(files))
        #expect(command(8) == nil)
        #expect(command(30) == nil)
        #expect(IslandKeyChord(code: 30).pageStepEvent == .stepPage(forward: true))
    }
}
