import Foundation
import Testing
@testable import LiltCore

@Suite("Reading a picture")
struct FileReadingTests {
    private func line(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double = 0.03) -> ReadLine {
        ReadLine(text: text, area: PictureArea(x: x, y: y, width: width, height: height))
    }

    private func code(_ payload: String, isQR: Bool = true) -> ReadCode {
        ReadCode(payload: payload, isQR: isQR, area: PictureArea(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
    }

    /// The places are those Vision gave for a drawn receipt: all dishes first, then all prices.
    @Test func aReceiptIsReadRowByRow() {
        let lines = [
            line("CORNER CAFE", 0.06, 0.064, 0.23), line("2 Flat white", 0.06, 0.249, 0.25), line("1 Orange juice, large", 0.05, 0.373, 0.45),
            line("TOTAL", 0.05, 0.560, 0.11), line("7.60", 0.86, 0.246, 0.09), line("4.50", 0.86, 0.373, 0.09), line("16.83", 0.83, 0.558, 0.11),
        ]
        #expect(ReadLine.text(of: lines) == "CORNER CAFE\n2 Flat white\t7.60\n1 Orange juice, large\t4.50\nTOTAL\t16.83")
    }

    @Test func columnsOfProseStayOneAfterTheOther() {
        let left = ["The quick brown fox jumps over the lazy dog", "band plays on. Every morning the ferry", "on one by one."]
        let right = ["Second column. Rivers carry more than water", "carry stories, wood, letters and the", "we walked some more."]
        let lines = left.enumerated().map { line($1, 0.04, 0.08 + 0.05 * Double($0), 0.42) } + right.enumerated().map { line($1, 0.53, 0.08 + 0.05 * Double($0), 0.41) }
        #expect(ReadLine.text(of: lines) == (left + right).joined(separator: "\n"))
    }

    @Test func onePieceAndNoPiece() {
        #expect(ReadLine.text(of: []) == "")
        #expect(ReadLine.text(of: [line("Hello", 0, 0, 0.5)]) == "Hello")
    }

    @Test func aTallPictureIsReadInSlicesThatMeet() throws {
        #expect(PictureSlices(width: 1200, height: 1600).slices == [0..<1600])
        // A phone's screen is one picture.
        #expect(PictureSlices(width: 1179, height: 2556).slices.count == 1)
        let tall = PictureSlices(width: 800, height: 9000)
        #expect(tall.slices.first?.lowerBound == 0 && tall.slices.last?.upperBound == 9000)
        for (above, below) in zip(tall.slices, tall.slices.dropFirst()) { #expect(above.upperBound - below.lowerBound == 200) }
        // Every line is there once, wherever it is, and in its place.
        for middle in stride(from: 10.0, to: 8990, by: 37) {
            let found = tall.slices.indices.compactMap { index -> PictureArea? in
                let slice = tall.slices[index]
                guard Double(slice.lowerBound) <= middle - 10, middle + 10 <= Double(slice.upperBound) else { return nil }
                return tall.area(PictureArea(x: 0.1, y: (middle - 10 - Double(slice.lowerBound)) / Double(slice.count), width: 0.5, height: 20 / Double(slice.count)), in: index)
            }
            #expect(found.count == 1, "\(middle)")
            #expect(abs(try #require(found.first).middle * 9000 - middle) < 0.001)
        }
    }

    @Test func wordsAreCountedAndShownInOneLine() {
        let reading = FileReading(text: "Dear Sam,\n\nthe  boat leaves\tat seven.", areas: [], codes: [])
        #expect(reading.title == "Copied 7 words")
        #expect(reading.detail == "Dear Sam, the boat leaves at seven.")
        #expect(reading.copied == "Dear Sam,\n\nthe  boat leaves\tat seven.")
        #expect(FileReading(text: "Stop", areas: [], codes: []).title == "Copied 1 word")
        #expect(FileReading(text: "", areas: [], codes: []).isEmpty)
    }

    @Test func aCodeWithAnAddressOffersToOpenIt() {
        let alone = FileReading(text: "", areas: [], codes: [code("https://example.com/menu?table=4")])
        #expect(alone.title == "example.com" && alone.detail == "https://example.com/menu?table=4")
        #expect(alone.copied == "https://example.com/menu?table=4" && alone.note == "Copied")
        let work = FileWork(number: 1, kind: .copyText, files: ["/p/a.png"], phase: .read(alone))
        #expect(work.actions.map(\.id) == ["openLink"])
        // With words around it, those are what was asked for.
        let poster = FileReading(text: "Scan me", areas: [], codes: [code("https://example.com")])
        #expect(FileWork(number: 1, kind: .copyText, files: ["/p/a.png"], phase: .read(poster)).actions.map(\.id) == ["openLink", "copy"])
        #expect(poster.copied == "Scan me" && poster.detail == "https://example.com" && poster.note == "Copied 2 words")
    }

    /// Whoever printed the code chose its words, so the island names the address that would really open.
    @Test func onlyAnAddressOfTheWebOpensAndItsHostIsTheRealOne() {
        for payload in ["tel:112", "file:///etc/passwd", "javascript:alert(1)", "shortcuts://run-shortcut?name=x", "x-apple.systempreferences:", "https://", "just words"] {
            #expect(code(payload).content == .words(payload), "\(payload)")
        }
        guard case .link(_, let host) = code("https://apple.com@evil.example/login").content else { return #expect(Bool(false), "no link") }
        #expect(host == "evil.example")
        // The end of a long one is what counts, so that is what is left of it.
        let long = FileReading(text: "", areas: [], codes: [code("https://accounts.google.com.security-check.verify.evil.example/a")])
        #expect(long.title.hasSuffix(".verify.evil.example") && long.title.first == "…" && long.title.count == 26)
        // With a Cyrillic letter it is another host: shown as its real name, or not opened at all.
        switch code("https://\u{0430}pple.com").content {
        case .link(_, let host): #expect(host.hasPrefix("xn--"))
        case .words: break
        default: Issue.record("neither")
        }
    }

    /// Whoever sees one can sign in with it from then on.
    @Test func aCodeForSigningInStaysHidden() {
        for payload in ["otpauth://totp/Mail:sam?secret=JBSWY3DPEHPK3PXP", "OTPAUTH-MIGRATION://offline?data=JBSWY3DP"] {
            let reading = FileReading(text: "", areas: [], codes: [code(payload)])
            #expect(reading.copied == nil && !(reading.title + reading.detail).contains("JBSWY"))
            #expect(FileWork(number: 1, kind: .copyText, files: ["/p/a.png"], phase: .read(reading)).actions.map(\.title) == ["Copy Secret"])
        }
    }

    @Test func aNetworkCodeOffersItsPasswordWithoutShowingIt() {
        #expect(code("WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;").content == .wifi(name: "Harbor Guest", password: "seagull-42"))
        #expect(code(#"WIFI:T:WPA;P:a\;b\\c;S:Caf\:e;H:true;;"#).content == .wifi(name: "Caf:e", password: #"a;b\c"#))
        #expect(code("WIFI:S:Open;T:nopass;;").content == .wifi(name: "Open", password: nil))
        // One that is not written as it should be holds a password all the same.
        for payload in ["WIFI:T:WPA;P:seagull-42;;", "WIFI:S:;P:seagull-42;;", "wifi:p:seagull-42", "WIFI: SSID:; PASS:seagull-42;;"] {
            #expect(code(payload).content == .wifi(name: nil, password: "seagull-42"), "\(payload)")
            #expect(FileReading(text: "", areas: [], codes: [code(payload)]).copied == nil)
        }
        // Without any of that it is only a sentence.
        #expect(code("WiFi: ask at the bar").content == .words("WiFi: ask at the bar"))
        let reading = FileReading(text: "Join us", areas: [], codes: [code("WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;")])
        #expect(reading.title == "Wi-Fi: Harbor Guest" && !reading.detail.contains("seagull"))
        #expect(FileWork(number: 1, kind: .copyText, files: ["/p/a.png"], phase: .read(reading)).actions.map(\.title) == ["Copy Password"])
        // Nothing is copied before that is pressed.
        let alone = FileReading(text: "", areas: [], codes: [code("WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;")])
        #expect(alone.copied == nil && alone.note == nil)
        // The same beside another code.
        let both = FileReading(text: "", areas: [], codes: [code("WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;"), code("https://example.com")])
        #expect(both.detail == "Wi-Fi: Harbor Guest, https://example.com" && both.copied == "https://example.com")
    }

    @Test func aPrintedPasswordWaitsForAPress() {
        let wifi = code("WIFI:S:Guest;P:sample-pass;;")
        let reading = FileReading(text: "Password: sample-pass", areas: [], codes: [wifi, code("https://example.com")])
        #expect(reading.copied == nil && reading.note?.contains("Copied") != true)
        #expect(reading.clipboardText == reading.text && reading.concealsText)
    }

    @Test func whatCouldNotBeReadIsSaid() {
        #expect(FileReading(text: "Hello there", areas: [], codes: [], leftOut: 1).title == "Copied 2 words, 1 file left out")
        let link = code("https://example.com"), wifi = code("WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;")
        #expect(FileReading(text: "Hello there", areas: [], codes: [link], leftOut: 2).note == "Copied 2 words, 2 files left out")
        #expect(FileReading(text: "", areas: [], codes: [link], leftOut: 1).note == "Copied, 1 file left out")
        #expect(FileReading(text: "", areas: [], codes: [wifi], leftOut: 1).note == "1 file left out")
        #expect(FileReading(text: "Hello there", areas: [], codes: [], leftOut: 1, pagesLeftOut: 2).title == "Copied 2 words, 1 file and 2 pages left out")
    }

    @Test func severalCodesAreCopiedTogether() {
        let reading = FileReading(text: "", areas: [], codes: [code("4006381333931", isQR: false), code("https://example.com")])
        #expect(reading.title == "2 codes" && reading.copied == "4006381333931\nhttps://example.com" && reading.note == "Copied")
        #expect(FileWork(number: 1, kind: .copyText, files: ["/p/a.png"], phase: .read(reading)).actions.isEmpty)
        #expect(FileReading(text: "", areas: [], codes: [code("4006381333931", isQR: false)]).title == "Barcode")
    }

    /// Signs that turn the direction of writing could make one address look like another.
    @Test func hiddenSignsAreWrittenOut() {
        #expect(FileReading(text: "", areas: [], codes: [code("pay\u{202E}moc")]).detail == #"pay\u{202E}moc"#)
        #expect(FileReading(text: "a\u{200B}b", areas: [], codes: []).detail == #"a\u{200B}b"#)
    }
}
