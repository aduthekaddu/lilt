import Foundation

/// A part of a picture, in shares of its width and height, counted from its top left corner.
public struct PictureArea: Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var middle: Double { y + height / 2 }
}

/// Words found in one place of a picture or on a page.
public struct ReadLine: Equatable, Sendable {
    public var text: String
    public var area: PictureArea

    public init(text: String, area: PictureArea) {
        self.text = text
        self.area = area
    }

    /// The words of `lines`, which come in reading order. Vision reads a receipt as a column of dishes and then a column
    /// of prices. So where the pieces beside each other are short, each row becomes one line, with a tab between its
    /// pieces, as a sheet takes them. Columns of prose stay one after the other.
    public static func text(of lines: [ReadLine]) -> String {
        let rows = rows(of: lines)
        let beside = rows.flatMap { $0.dropFirst() }.map(\.text.count).sorted()
        guard !beside.isEmpty, beside[beside.count / 2] <= longestCell else { return lines.map(\.text).joined(separator: "\n") }
        return rows.map { $0.map(\.text).joined(separator: "\t") }.joined(separator: "\n")
    }

    private static let longestCell = 16

    /// From top to bottom, and each from left to right.
    private static func rows(of lines: [ReadLine]) -> [[ReadLine]] {
        var rows: [[ReadLine]] = []
        for line in lines.sorted(by: { $0.area.middle < $1.area.middle }) {
            if let first = rows.last?.first, line.area.middle - first.area.middle < min(first.area.height, line.area.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { $0.sorted { $0.area.x < $1.area.x } }
    }
}

/// How a tall picture, such as a long chat or a web page, is read: Vision makes a picture smaller before it looks, and
/// finds not one word in one that is ten times as tall as it is wide.
public struct PictureSlices: Equatable, Sendable {
    /// From top to bottom, in pixels. Each begins above the end of the one before it.
    public let slices: [Range<Int>]
    private let height: Int
    private static let overlap = 200

    public init(width: Int, height: Int) {
        self.height = height
        let slice = max(1600, width * 3 / 2)
        guard height > slice * 3 / 2 else {
            slices = [0..<height]
            return
        }
        var slices: [Range<Int>] = [], top = 0
        while top + slice < height {
            slices.append(top..<top + slice)
            top += slice - Self.overlap
        }
        slices.append(top..<height)
        self.slices = slices
    }

    /// Where an area of slice `index` is in the whole picture.
    public func whole(_ area: PictureArea, in index: Int) -> PictureArea {
        let slice = slices[index]
        var whole = area
        whole.y = (Double(slice.lowerBound) + area.y * Double(slice.count)) / Double(height)
        whole.height = area.height * Double(slice.count) / Double(height)
        return whole
    }

    /// The same, but nil for one that the slice beside it shows better, so that a line both of them hold is there once,
    /// from the slice that does not cut it.
    public func area(_ area: PictureArea, in index: Int) -> PictureArea? {
        let slice = slices[index], whole = whole(area, in: index)
        let middle = whole.middle * Double(height)
        if index > 0, middle < Double(slice.lowerBound + Self.overlap / 2) { return nil }
        if index < slices.count - 1, middle >= Double(slices[index + 1].lowerBound + Self.overlap / 2) { return nil }
        return whole
    }
}

/// A QR code or barcode, and what it holds.
public struct ReadCode: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// Only an address of the web, so that opening it never does anything but show a page.
        case link(URL, host: String)
        /// Without a name when the code does not give one.
        case wifi(name: String?, password: String?)
        /// What an authenticator app is set up with. Whoever has it can sign in.
        case signIn
        case words(String)
    }

    public var payload: String
    public var isQR: Bool
    /// Nil on a page or in a file further back than the first, which is the one the island shows.
    public var area: PictureArea?
    public let content: Content

    public init(payload: String, isQR: Bool, area: PictureArea?) {
        self.payload = payload
        self.isQR = isQR
        self.area = area
        content = Self.content(of: payload)
    }

    /// What may stand on the screen of it: everything but a secret.
    var shown: String {
        switch content {
        case .wifi(let name, _): name.map { "Wi-Fi: \(AgentText.visible($0))" } ?? "Wi-Fi code"
        case .signIn: "Sign-in code"
        case .link, .words: AgentText.visible(payload)
        }
    }

    /// Its payload holds something that nobody else should see.
    var isSecret: Bool {
        switch content {
        case .wifi, .signIn: true
        case .link, .words: false
        }
    }

    private static func content(of payload: String) -> Content {
        let text = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        // Foundation writes an address in other letters as its `xn--` form, so a look-alike is told apart by its host.
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty, host.allSatisfy(\.isASCII) {
            return .link(url, host: host)
        }
        if ["otpauth:", "otpauth-migration:"].contains(where: text.lowercased().hasPrefix) { return .signIn }
        if let wifi = wifi(text) { return wifi }
        return .words(text)
    }

    /// `WIFI:S:<name>;T:WPA;P:<password>;;`, with a backslash before a `;`, `,`, `:`, `"` or `\` that belongs to a value.
    private static func wifi(_ text: String) -> Content? {
        guard text.uppercased().hasPrefix("WIFI:") else { return nil }
        var fields: [String: String] = [:], key: String?, value = "", isEscaped = false
        for character in text.dropFirst(5) {
            if isEscaped {
                value.append(character)
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == ":", key == nil {
                key = value.trimmingCharacters(in: .whitespaces).uppercased()
                value = ""
            } else if character == ";" {
                if let key { fields[key] = value }
                key = nil
                value = ""
            } else {
                value.append(character)
            }
        }
        // The last one can be without its `;`.
        if let key, fields[key] == nil { fields[key] = value }
        // Some who write one by hand spell them out.
        let names = ["S", "SSID"], passwords = ["P", "PASS", "PASSWORD"]
        // A sentence can begin with the word as well.
        guard (names + passwords + ["T"]).contains(where: { fields[$0] != nil }) else { return nil }
        func field(_ keys: [String]) -> String? { keys.compactMap { fields[$0] }.first { !$0.isEmpty } }
        return .wifi(name: field(names), password: field(passwords))
    }
}

/// What Copy Text found in a picture or a PDF.
public struct FileReading: Equatable, Sendable {
    public let text: String
    public let words: Int
    /// The text without its line breaks, as far as it is shown.
    public let preview: String
    /// Where the words of the first picture or page are.
    public let areas: [PictureArea]
    public let codes: [ReadCode]
    /// Files that nothing could be read from, beside those that gave something.
    public let leftOut: Int
    /// The same for single pages of a file.
    public let pagesLeftOut: Int

    /// More of them would only hide the picture.
    public static let mostAreas = 80
    static let previewLength = 240

    public init(text: String, areas: [PictureArea], codes: [ReadCode], leftOut: Int = 0, pagesLeftOut: Int = 0) {
        self.text = text
        self.leftOut = leftOut
        self.pagesLeftOut = pagesLeftOut
        words = text.split(whereSeparator: \.isWhitespace).count
        preview = String(AgentText.visible(text.split(whereSeparator: \.isWhitespace).prefix(80).joined(separator: " ")).prefix(Self.previewLength))
        self.areas = Array(areas.prefix(Self.mostAreas))
        self.codes = codes
        if !text.isEmpty, codes.contains(where: { code in
            switch code.content {
            case .wifi(_, let password): text.contains(code.payload) || (password.map { text.contains($0) } ?? false)
            case .signIn: true
            case .link, .words: false
            }
        }) { copyState = .waiting }
    }

    public var isEmpty: Bool { text.isEmpty && codes.isEmpty }

    private enum CopyState: Sendable { case automatic, waiting, pressed }
    private var copyState = CopyState.automatic

    /// A newer copy or a newer request leaves these words for a button.
    public mutating func waitForCopy() {
        if clipboardText != nil { copyState = .waiting }
    }

    mutating func copiedByHand() { copyState = .pressed }

    /// A page with a secret code stays out of clipboard history even if the reader misspelled the password.
    public var concealsText: Bool { !text.isEmpty && codes.contains(where: \.isSecret) }

    /// The words or codes that went to the clipboard.
    public var copied: String? { copyState == .waiting ? nil : clipboardText }

    /// A press can copy the words, or all the public codes when there are no words.
    public var clipboardText: String? {
        guard text.isEmpty else { return text }
        let open = codes.filter { !$0.isSecret }
        return open.isEmpty ? nil : open.map(\.payload).joined(separator: "\n")
    }

    /// The one code that a button can act on.
    public var code: ReadCode? { codes.count == 1 ? codes[0] : nil }

    public var title: String {
        guard let code else { return codes.isEmpty ? copiedWords + missing : "\(codes.count) codes" }
        return switch code.content {
        case .link(_, let host): Self.shortHost(host)
        case .wifi, .signIn: code.shown
        case .words: code.isQR ? "QR code" : "Barcode"
        }
    }

    public var detail: String {
        guard let code else {
            return codes.isEmpty ? preview : codes.map(\.shown).joined(separator: ", ")
        }
        return switch code.content {
        case .wifi(_, let password): password == nil ? "No password" : "The code holds its password"
        case .signIn: "Scan it with an authenticator app"
        case .link, .words: code.shown
        }
    }

    /// The end of a host tells whose it is, so that is what stays of a long one.
    static func shortHost(_ host: String) -> String {
        let shown = AgentText.visible(host)
        return shown.count <= 26 ? shown : "…\(shown.suffix(25))"
    }

    /// What is on the clipboard, where `title` and `detail` speak of the codes.
    public var note: String? {
        guard !codes.isEmpty else { return nil }
        guard copied != nil else { return left.isEmpty ? nil : "\(left) left out" }
        return (text.isEmpty ? "Copied" : copiedWords) + missing
    }

    private var left: String {
        [(leftOut, "file"), (pagesLeftOut, "page")].filter { $0.0 > 0 }.map { $0.0 == 1 ? "1 \($0.1)" : "\($0.0) \($0.1)s" }.joined(separator: " and ")
    }
    private var missing: String { left.isEmpty ? "" : ", \(left) left out" }
    private var copiedWords: String {
        (copyState == .waiting ? "Found " : "Copied ") + (words == 1 ? "1 word" : "\(words.formatted()) words")
    }
}
