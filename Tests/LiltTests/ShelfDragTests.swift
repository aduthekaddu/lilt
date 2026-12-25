import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Lilt
import LiltCore

/// A drag out of the shelf carries the file itself. SwiftUI turns a provider that offers content
/// first ("public.rtf") into a file promise named after the type, and Finder then writes
/// "rich text (RTF).rtf" instead of copying the file under its own name.
@MainActor
@Suite("Dragging a file out of the shelf")
struct ShelfDragTests {
    @Test(arguments: [("beta.rtf", false), ("alpha.txt", false), ("shot.png", false), ("Folder", true), ("My App.app", true)])
    func aDraggedFileOffersItselfAndNoContent(name: String, isDirectory: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-drag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        if isDirectory {
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        } else {
            try Data("sample".utf8).write(to: file)
        }

        let provider = ShelfDrag.provider(for: ShelfItem(path: file.path, name: name, isDirectory: isDirectory))
        #expect(provider.registeredTypeIdentifiers.first == UTType.fileURL.identifier)
        // A URL is not content: neither type makes a file promise.
        #expect(Set(provider.registeredTypeIdentifiers) == [UTType.fileURL.identifier, UTType.url.identifier])

        // Lilt's own tray accepts file URLs and reads them this way.
        #expect(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let urls = await withCheckedContinuation { done in URLCollector.load([provider]) { done.resume(returning: $0) } }
        #expect(urls.map(\.path) == [file.path])
        #expect(urls.map(\.lastPathComponent) == [name])
        #expect(urls.map(\.hasDirectoryPath) == [isDirectory])
    }

    @Test func aFileThatIsNotAvailableIsNotDragged() {
        let gone = ShelfItem(path: "/Users/me/gone.txt", name: "gone.txt", isDirectory: false, isAvailable: false)
        #expect(ShelfDrag.provider(for: gone).registeredTypeIdentifiers.isEmpty)
    }
}
