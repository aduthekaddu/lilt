/// Tells a picture file that ends too soon, as one does while it is still being downloaded, or on a card that was pulled
/// out. macOS fills what is missing with grey and says nothing of it.
public enum PictureFile {
    /// `read` gives up to so many bytes from a place on, and fewer only at the end of the file. False for a format that
    /// does not say where it ends.
    public static func isCutShort(size: Int, read: (_ from: Int, _ count: Int) -> [UInt8]) -> Bool {
        let start = read(0, 12)
        if start.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return !pngEnds(read) }
        if start.starts(with: [0xFF, 0xD8]) { return !jpegEnds(read) }
        guard start.count == 12 else { return true }
        // HEIC and its relatives.
        if start[4..<8].elementsEqual("ftyp".utf8) { return !boxesEnd(size, read) }
        if start.starts(with: "RIFF".utf8) { return 8 + number(start[4..<8].reversed()) > size }
        return false
    }

    /// One chunk after the other: its length, its name, what it holds, and four bytes to check it by.
    private static func pngEnds(_ read: (Int, Int) -> [UInt8]) -> Bool {
        var place = 8
        while true {
            let head = read(place, 8)
            // A name is four letters. Room that is kept for a download holds zeros.
            guard head.count == 8, head[4...].allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return false }
            if head[4...].elementsEqual("IEND".utf8) { return true }
            place += 12 + number(head[0..<4])
        }
    }

    /// One segment after the other, each after a mark of `FF` and its kind. The picture itself follows a mark of its own, and
    /// has `FF` in it only where a zero says that it is none.
    private static func jpegEnds(_ read: (Int, Int) -> [UInt8]) -> Bool {
        var place = 2
        while true {
            let head = read(place, 4)
            guard head.count >= 2 else { return false }
            // Not written as it should be, which says nothing of its end.
            guard head[0] == 0xFF else { return true }
            switch head[1] {
            case 0xD9: return true
            case 0xFF: place += 1
            case 0x01, 0xD0...0xD8: place += 2
            default:
                guard head.count == 4 else { return false }
                place += 2 + number(head[2..<4])
                if head[1] == 0xDA {
                    guard let next = mark(from: place, read) else { return false }
                    place = next
                }
            }
        }
    }

    /// Where the next segment starts, behind a piece of the picture.
    private static func mark(from start: Int, _ read: (Int, Int) -> [UInt8]) -> Int? {
        var place = start
        while true {
            let block = read(place, 1 << 18)
            guard block.count > 1 else { return nil }
            for index in 0..<block.count - 1 where block[index] == 0xFF {
                // The others stand in the middle of the picture.
                if ![0x00, 0xFF].contains(block[index + 1]), !(0xD0...0xD7).contains(block[index + 1]) { return place + index }
            }
            place += block.count - 1
        }
    }

    private static func boxesEnd(_ size: Int, _ read: (Int, Int) -> [UInt8]) -> Bool {
        var place = 0
        while place < size {
            let head = read(place, 16)
            guard head.count >= 8 else { return false }
            var length = number(head[0..<4])
            // The last one can go on to the end, and a large one has its length further back.
            if length == 0 { return true }
            if length == 1, head.count == 16 { length = number(head[8..<16]) }
            guard length >= 8 else { return true }
            guard length <= size - place else { return false }
            place += length
        }
        return true
    }

    private static func number(_ bytes: some Sequence<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }
}
