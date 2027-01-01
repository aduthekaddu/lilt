import Testing
@testable import LiltCore

@Suite struct PictureFileTests {
    private static let png = joined([[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], chunk("IHDR", 13), chunk("IDAT", 300), chunk("IDAT", 40), chunk("IEND", 0)])
    /// With a small picture inside its first segment, and two passes over the large one.
    private static let jpeg = joined([[0xFF, 0xD8], segment(0xE1, [0xFF, 0xD8, 1, 2, 0xFF, 0xD9]), segment(0xDB, [1, 2, 3]), segment(0xDA, [1]),
                                      [7, 0xFF, 0x00, 8, 0xFF, 0xD3, 9, 9], segment(0xC4, [5, 5]), segment(0xDA, [2]), [6, 0xFF, 0x00], [0xFF, 0xD9]])
    private static let heic = joined([box("ftyp", 12), box("meta", 80), box("mdat", 200)])
    private static let webp = joined([Array("RIFF".utf8), [44, 0, 0, 0], Array("WEBP".utf8), [UInt8](repeating: 3, count: 40)])

    private static func joined(_ parts: [[UInt8]]) -> [UInt8] { parts.flatMap { $0 } }
    private static func chunk(_ name: String, _ count: Int) -> [UInt8] {
        joined([[0, 0, UInt8(count >> 8), UInt8(count & 255)], Array(name.utf8), [UInt8](repeating: 9, count: count + 4)])
    }
    private static func segment(_ kind: UInt8, _ body: [UInt8]) -> [UInt8] { joined([[0xFF, kind, 0, UInt8(body.count + 2)], body]) }
    private static func box(_ name: String, _ count: Int) -> [UInt8] { joined([[0, 0, 0, UInt8(count + 8)], Array(name.utf8), [UInt8](repeating: 1, count: count)]) }

    private func isCutShort(_ bytes: [UInt8]) -> Bool {
        PictureFile.isCutShort(size: bytes.count) { from, count in Array(bytes.dropFirst(from).prefix(count)) }
    }

    /// At whatever byte it breaks off.
    @Test func aPictureThatEndsTooSoonIsTold() {
        for (name, picture) in [("png", Self.png), ("jpeg", Self.jpeg), ("heic", Self.heic), ("webp", Self.webp)] {
            #expect(!isCutShort(picture), "\(name)")
            // The four last bytes of a PNG only check what is before them.
            // A HEIC that ends right behind one of its boxes cannot be told.
            for count in 1..<picture.count - 4 where name != "heic" || ![20, 108].contains(count) {
                #expect(isCutShort(Array(picture.prefix(count))), "\(name) \(count)")
            }
        }
    }

    /// Room for the whole of it is there from the start.
    @Test func zerosAreNoPicture() {
        for picture in [Self.png, Self.jpeg] { #expect(isCutShort(picture.prefix(30) + [UInt8](repeating: 0, count: 5000))) }
    }

    /// Cameras put more behind the end, and some formats do not say where that is.
    @Test func whatCannotBeToldIsLeftAlone() {
        for picture in [Self.png, Self.jpeg, Self.webp] { #expect(!isCutShort(picture + [1, 2, 3])) }
        #expect(!isCutShort(Array("GIF89a".utf8) + [UInt8](repeating: 1, count: 20)))
        #expect(!isCutShort([0x49, 0x49, 0x2A, 0] + [UInt8](repeating: 1, count: 20)))
    }
}
