import Foundation
import Testing
@testable import LiltCore

@Suite("Shelf files")
struct ShelfFileTests {
    @Test func imagesPDFsAndVideosGetThumbnails() {
        for name in ["photo.png", "Holiday.JPG", "scan.heic", "Quarterly Report.pdf", "clip.mov", "talk.mp4",
                     "📸 Holiday photo from the beach trip with a really long file name that keeps going.png"] {
            #expect(ShelfFile.wantsThumbnail(name: name, isDirectory: false), "\(name)")
        }
    }

    @Test func foldersAndOtherFilesKeepTheirIcons() {
        for name in ["big-archive.bin", "Golden Hour.mp3", "notes.txt", "archive.zip", "README", "Makefile"] {
            #expect(!ShelfFile.wantsThumbnail(name: name, isDirectory: false), "\(name)")
        }
        // A folder named like an image is still a folder.
        #expect(!ShelfFile.wantsThumbnail(name: "Project Files", isDirectory: true))
        #expect(!ShelfFile.wantsThumbnail(name: "Shots.png", isDirectory: true))
    }

    @Test func theSpokenLabelIsTheNameAndKindNeverThePath() {
        func label(_ name: String, isDirectory: Bool = false) -> String {
            ShelfFile.spokenLabel(for: ShelfItem(path: "/Users/me/\(name)", name: name, isDirectory: isDirectory))
        }
        let folder = label("Project Files", isDirectory: true)
        #expect(folder.hasPrefix("Project Files, "))
        #expect(folder.lowercased().hasSuffix("folder"))
        let pdf = label("Quarterly Report.pdf")
        #expect(pdf.hasPrefix("Quarterly Report.pdf, "))
        #expect(pdf.contains("PDF"))
        #expect(ShelfFile.kind(name: "README", isDirectory: false) == "Document")
        for label in [folder, pdf, label("big-archive.bin")] {
            #expect(!label.contains("/"))
        }
    }

    /// An app or a document that is a folder on disk is not one to the person using it.
    @Test func aPackageIsNotCalledAFolder() {
        let folder = ShelfFile.kind(name: "Project Files", isDirectory: true)
        for name in ["Calculator.app", "Letter.rtfd"] {
            #expect(ShelfFile.kind(name: name, isDirectory: true) != folder, "\(name)")
        }
        #expect(ShelfFile.kind(name: "Lilt 1.0", isDirectory: true) == folder)
    }

    @Test func theSpokenLabelSaysWhenTheFileCannotBeFound() {
        let gone = ShelfItem(path: "/Users/me/README", name: "README", isDirectory: false, isAvailable: false)
        #expect(ShelfFile.spokenLabel(for: gone) == "README, Document, Not found")
    }

    @Test func aTrashIsTheUsersICloudDrivesOrAnotherVolumes() {
        for path in ["/Users/me/.Trash/a.txt", "/Users/me/.Trash/Folder/a.txt", "/Volumes/USB/.Trashes/501/a.txt",
                     "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/.Trash/a.txt"] {
            #expect(ShelfFile.isInTrash(path), "\(path)")
        }
        for path in ["/Users/me/Trash/a.txt", "/Users/me/Documents/my.Trash", "/Users/me/a.txt"] {
            #expect(!ShelfFile.isInTrash(path), "\(path)")
        }
    }
}

@Suite("Shelf names")
struct ShelfNameTests {
    private func fits(_ width: Int) -> (String) -> Bool { { $0.count <= width } }

    @Test func aShortNameStaysOnOneLine() {
        #expect(ShelfName.lines("photo.png", fits: fits(20)) == ["photo.png"])
        #expect(ShelfName.lines("H.png", fits: fits(8)) == ["H.png"])
    }

    @Test func twoLinesBreakAtASpaceAndKeepTheEnding() {
        // "Quarterly Report.pdf" no longer collapses to "Quar…t.pdf".
        let lines = ShelfName.lines("Quarterly Report.pdf", fits: fits(12))
        #expect(lines == ["Quarterly", "Report.pdf"])
        #expect(!lines[0].contains("…"))
    }

    @Test func anUnbrokenNameUsesASecondLine() {
        let lines = ShelfName.lines("big-archive.bin", fits: fits(8))
        #expect(lines.count == 2)
        #expect(lines.joined() == "big-archive.bin")
        #expect(!lines[0].contains("…"))
        #expect(!lines[1].contains("…"))
    }

    @Test func onlyTheSecondLineIsCutInTheMiddle() {
        let name = "📸 Holiday photo from the beach trip with a really long file name that keeps going.png"
        let lines = ShelfName.lines(name, fits: fits(16))
        #expect(lines.count == 2)
        #expect(!lines[0].contains("…"))
        #expect(lines[1].contains("…"))
        #expect(lines[1].hasSuffix(".png"))
        #expect(lines[0].count <= 16)
        #expect(lines[1].count <= 16)
        #expect(name.hasPrefix(lines[0]))
    }
}

@Suite("Thumbnail cache")
struct ThumbnailCacheTests {
    private typealias Cache = ThumbnailCache<String>
    private let monday = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func keysAreTheFileAndThePixelSize() {
        let retina = Cache.Key(path: "/tmp/a.png", side: 38, scale: 2)
        #expect(retina.pixels == 76)
        #expect(Cache.Key(path: "/tmp/a.png", side: 38, scale: 1).pixels == 38)
        // Fractional sizes round up, so a thumbnail is never drawn larger than it was made.
        #expect(Cache.Key(path: "/tmp/a.png", side: 38.2, scale: 2).pixels == 77)
        var cache = Cache()
        cache.store("a@2x", for: retina, modified: monday, bytes: 100)
        // Another size or another file is another entry.
        #expect(cache.image(for: Cache.Key(path: "/tmp/a.png", side: 38, scale: 1), modified: monday) == nil)
        #expect(cache.image(for: Cache.Key(path: "/tmp/b.png", side: 38, scale: 2), modified: monday) == nil)
        #expect(cache.image(for: retina, modified: monday) == "a@2x")
    }

    @Test func anEditedFileIsThumbnailedAgain() {
        let key = Cache.Key(path: "/tmp/a.png", side: 38, scale: 2)
        var cache = Cache()
        cache.store("old", for: key, modified: monday, bytes: 100)
        let edited = monday.addingTimeInterval(60)
        #expect(cache.image(for: key, modified: edited) == nil)
        // The old one still shows at once while the new one is made, and is then replaced in place.
        #expect(cache.peek(key) == "old")
        cache.store("new", for: key, modified: edited, bytes: 120)
        #expect(cache.count == 1)
        #expect(cache.bytes == 120)
        #expect(cache.image(for: key, modified: edited) == "new")
    }

    @Test func theCountLimitDropsTheLeastRecentlyUsed() {
        var cache = Cache(limits: .init(count: 3, bytes: 1_000_000))
        let keys = (0..<4).map { Cache.Key(path: "/tmp/\($0).png", side: 38, scale: 2) }
        for key in keys.prefix(3) { cache.store(key.path, for: key, modified: nil, bytes: 10) }
        // Using the first makes the second the oldest.
        #expect(cache.image(for: keys[0], modified: nil) != nil)
        let dropped = cache.store(keys[3].path, for: keys[3], modified: nil, bytes: 10)
        #expect(dropped == [keys[1]])
        #expect(cache.count == 3)
        #expect(cache.peek(keys[1]) == nil)
        #expect(cache.peek(keys[0]) != nil && cache.peek(keys[3]) != nil)
    }

    @Test func theByteLimitHolds() {
        var cache = Cache(limits: .init(count: 100, bytes: 250))
        let keys = (0..<3).map { Cache.Key(path: "/tmp/\($0).png", side: 38, scale: 2) }
        cache.store("0", for: keys[0], modified: nil, bytes: 100)
        cache.store("1", for: keys[1], modified: nil, bytes: 100)
        let dropped = cache.store("2", for: keys[2], modified: nil, bytes: 100)
        #expect(dropped == [keys[0]])
        #expect(cache.bytes == 200)
        // One larger than the whole budget is not kept, and drops nothing.
        #expect(cache.store("huge", for: Cache.Key(path: "/tmp/huge.png", side: 38, scale: 2), modified: nil, bytes: 251).isEmpty)
        #expect(cache.count == 2)
        #expect(cache.bytes == 200)
    }

    @Test func theShelfBudgetIsSmall() {
        let limits = Cache.Limits.shelf
        #expect(limits.count == ShelfContent.maximumItems)
        #expect(limits.bytes == 2 * 1024 * 1024)
        // A Retina tile's thumbnail is about 23 KB, so a full shelf fits with room to spare.
        let tile = ThumbnailLimits.bytes(width: 76, height: 76)
        #expect(tile == 23_104)
        #expect(tile * limits.count <= limits.bytes)
    }

    @Test func byteSizeSaturatesInsteadOfTrapping() {
        #expect(ThumbnailLimits.bytes(width: 0, height: 10) == 0)
        #expect(ThumbnailLimits.bytes(width: -8, height: 40) == 0)
        #expect(ThumbnailLimits.bytes(width: 76, height: 76) == 23_104)
        // Wider than a pixel count that fits in an Int, including the four bytes a pixel.
        #expect(ThumbnailLimits.bytes(width: Int.max, height: Int.max) == Int.max)
        #expect(ThumbnailLimits.bytes(width: Int.max, height: 1) == Int.max)
        #expect(ThumbnailLimits.bytes(width: 1 << 62, height: 2) == Int.max)
        #expect(ThumbnailLimits.bytes(width: 1 << 61, height: 2) == Int.max)
    }
}
