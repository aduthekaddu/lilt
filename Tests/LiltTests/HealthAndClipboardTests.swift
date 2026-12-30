import AppKit
import Foundation
import Testing
@testable import Lilt

@MainActor
@Suite("Live footprint and clipboard shelf")
struct HealthAndClipboardTests {
    @Test func capturesProcessHealthAndComputesDeltaRates() throws {
        let first = try #require(ProcessHealthSnapshot.capture())
        #expect(first.physicalFootprintBytes > 0)

        let second = ProcessHealthSnapshot(
            timestamp: first.timestamp + 2.0,
            physicalFootprintBytes: 24 * 1024 * 1024,
            cpuNanoseconds: first.cpuNanoseconds + 100_000_000,
            packageIdleWakeups: first.packageIdleWakeups + 4,
            interruptWakeups: first.interruptWakeups + 2
        )
        let rates = ProcessHealthRates.compute(from: first, to: second)
        #expect(abs(rates.memoryMB - 24.0) < 0.01)
        #expect(abs(rates.cpuPercent - 5.0) < 0.01)
        #expect(abs(rates.wakeupsPerSecond - 2.0) < 0.01)
    }

    @Test(arguments: ["  Quick shelf note  \r\n", "   ", "a/b:c " + String(repeating: "🍎", count: 200),
                      "https://example.org/one https://example.org/two", "ftp://example.org", "https://example.org/one\nwords"])
    func plainText(_ text: String) throws {
        try capture { pb, directory in
            pb.setString(text, forType: .string)
            let urls = ClipboardShelf.capture(pb, directory: directory)
            if text == "   " {
                #expect(urls.isEmpty)
                return
            }
            let file = try #require(urls.first)
            #expect(file.pathExtension == "txt")
            #expect(try Data(contentsOf: file) == Data(text.utf8))
            let stem = file.deletingPathExtension().lastPathComponent
            #expect(stem.count <= 32 && !stem.contains(":"))
            if text.contains("Quick") { #expect(stem == "Quick shelf note") }
        }
    }

    @Test(arguments: [true, false])
    func webLink(titled: Bool) throws {
        try capture { pb, directory in
            let url = "https://example.org/help/intro?q=1"
            pb.setString(url, forType: .string)
            if titled {
                pb.setString(url, forType: .URL)
                pb.setString("Read me", forType: NSPasteboard.PasteboardType("public.url-name"))
            }
            let file = try #require(ClipboardShelf.capture(pb, directory: directory).first)
            #expect(file.lastPathComponent == (titled ? "Read me.webloc" : "example.org intro.webloc"))
            let contents = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))
            #expect(contents["URL"] == url)
            #expect(ClipboardShelf.link(in: file)?.absoluteString == url)
        }
    }

    /// Safari copies a picture together with its address, as a link and as plain text.
    @Test func aCopiedPictureStaysAPicture() throws {
        try capture { pb, directory in
            let picture = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
            pb.setData(try #require(picture.tiffRepresentation), forType: .tiff)
            pb.setString("https://example.org/cat.png", forType: .URL)
            pb.setString("https://example.org/cat.png", forType: .string)
            let file = try #require(ClipboardShelf.capture(pb, directory: directory).first)
            #expect(file.pathExtension == "png")
            #expect(NSImage(contentsOf: file) != nil)
        }
    }

    @Test(arguments: [true, false])
    func formattedText(bold: Bool) throws {
        try capture { pb, directory in
            let text = NSAttributedString(string: "Sample", attributes: [
                .font: bold ? NSFont.boldSystemFont(ofSize: 14) : NSFont.systemFont(ofSize: 18),
                .foregroundColor: NSColor.red
            ])
            let rtf = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            pb.setData(rtf, forType: .rtf)
            pb.setString(text.string, forType: .string)
            let file = try #require(ClipboardShelf.capture(pb, directory: directory).first)
            #expect(file.pathExtension == (bold ? "rtf" : "txt"))
            if bold { #expect(try Data(contentsOf: file) == rtf) }
        }
    }

    @Test func duplicateNamesKeepBothNotesAndLeadingSpaceDoesNotHideTheWords() throws {
        try capture { pb, directory in
            let prefix = String(repeating: " ", count: 100) + String(repeating: "a", count: 32)
            pb.setString(prefix, forType: .string)
            let one = try #require(ClipboardShelf.capture(pb, directory: directory).first)
            pb.setString(prefix + " again", forType: .string)
            let two = try #require(ClipboardShelf.capture(pb, directory: directory).first)
            #expect(one.lastPathComponent == String(repeating: "a", count: 32) + ".txt")
            #expect(two.lastPathComponent == String(repeating: "a", count: 30) + " 2.txt")
            #expect(try Data(contentsOf: one) == Data(prefix.utf8))
            #expect(try Data(contentsOf: two) == Data((prefix + " again").utf8))
        }
    }

    @Test(arguments: ["italic", "underline", "link"])
    func richOnlyPaste(_ style: String) throws {
        try capture { pb, directory in
            let text = NSMutableAttributedString(string: "Sample")
            let range = NSRange(location: 0, length: text.length)
            switch style {
            case "italic": text.addAttribute(.font, value: NSFontManager.shared.convert(NSFont.systemFont(ofSize: 14), toHaveTrait: .italicFontMask), range: range)
            case "underline": text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            default: text.addAttribute(.link, value: "https://example.org/", range: range)
            }
            let rtf = try text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            pb.setData(rtf, forType: .rtf)
            let file = try #require(ClipboardShelf.capture(pb, directory: directory).first)
            #expect(file.lastPathComponent == "Sample.rtf")
            #expect(try Data(contentsOf: file) == rtf)
        }
    }

    private func capture(_ check: (NSPasteboardItem, URL) throws -> Void) throws {
        let pb = NSPasteboardItem()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        try check(pb, directory)
    }

    @Test func pastesTextSnippetIntoShelfFile() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("Quick shelf note from test", forType: .string)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let urls = ClipboardShelf.urlsFromPasteboard(pb, directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try #require(urls.first)
        #expect(file.pathExtension == "txt")
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(contents == "Quick shelf note from test")
    }
}
