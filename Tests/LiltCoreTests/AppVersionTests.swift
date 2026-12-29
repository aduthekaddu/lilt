import Foundation
import Testing
@testable import LiltCore

@Suite("Version and About")
struct AppVersionTests {
    /// The repository's root, from this file's place in it.
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func theAboutLineShowsTheVersionAndBuild() {
        #expect(AppVersion.display(short: "1.0.0", build: "1") == "1.0.0 (1)")
        // A build number that only repeats the version adds nothing.
        #expect(AppVersion.display(short: "1.0.0", build: "1.0.0") == "1.0.0")
        #expect(AppVersion.display(short: "1.0.0", build: nil) == "1.0.0")
        #expect(AppVersion.display(short: "1.0.0", build: " ") == "1.0.0")
        // Run from SwiftPM, without an Info.plist.
        #expect(AppVersion.display(short: nil, build: "1") == "dev")
        #expect(AppVersion.display(short: "", build: nil) == "dev")
    }

    /// The build script has the version of the next release, and writes it where the app reads it.
    @Test func theBuildScriptWritesItsVersionAndBuild() throws {
        let script = try String(contentsOf: Self.root.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
        let lines = script.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.wholeMatch(of: /version=\$\{LILT_VERSION:-\d+\.\d+\.\d+\}/) != nil })
        #expect(lines.contains("build_number=${LILT_BUILD:-1}"))
        // The app's Info.plist takes both.
        #expect(script.contains("<key>CFBundleShortVersionString</key><string>$version</string>"))
        #expect(script.contains("<key>CFBundleVersion</key><string>$build_number</string>"))
    }

    /// A version is written into the plist unescaped, so anything but digits and dots fails the build
    /// before `swift build` runs.
    @Test(arguments: ["LILT_VERSION", "LILT_BUILD"])
    func theBuildScriptRejectsAVersionThatIsNotDigitsAndDots(name: String) throws {
        let script = Self.root.appendingPathComponent("scripts/build-app.sh")
        for value in ["1.0<injected", "1.0 & 2", "v1", "1 0", "1.0;exit"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path]
            var environment = ProcessInfo.processInfo.environment
            environment[name] = value
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            process.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(process.terminationStatus != 0, "\(name)=\(value) was accepted")
            #expect(output.contains("digits and dots"))
            #expect(!output.contains("Compiling"), "\(name)=\(value) reached the compiler")
        }
    }

    @Test func aboutNamesTheLicenseAndTheProject() throws {
        #expect(AppVersion.license == "Apache License 2.0")
        #expect(AppVersion.projectURL.absoluteString == "https://github.com/aduthekaddu/lilt")
        #expect(AppVersion.helpURL.absoluteString == "https://github.com/aduthekaddu/lilt#readme")
        #expect(AppVersion.reportBugURL.absoluteString == "https://github.com/aduthekaddu/lilt/issues/new")
        #expect(AppVersion.whatsNewURL.absoluteString == "https://github.com/aduthekaddu/lilt/releases")
        // The license the About section names is the one that ships.
        let license = try String(contentsOf: Self.root.appendingPathComponent("LICENSE"), encoding: .utf8)
        #expect(license.contains("Apache License") && license.contains("Version 2.0"))
    }
}

@Suite("Automation commands")
struct ShellLineTests {
    @Test func examplesBreakOnlyBetweenOptions() {
        for example in ShellLine.examples {
            #expect(example.text == example.parts.joined(separator: " "))
            // Every option starts its own part and keeps its value in it.
            for (index, part) in example.parts.enumerated() {
                let words = part.split(separator: " ")
                #expect(words.filter { $0.hasPrefix("--") }.count <= 1, "\(part)")
                if index > 0 { #expect(part.hasPrefix("--"), "\(part)") }
                if part.hasPrefix("--") { #expect(words.count >= 2, "\(part) keeps its value") }
            }
        }
        #expect(ShellLine.examples[0].text == "lilt activity start build --title \"Building\" --symbol hammer.fill --progress 0.4")
    }

    @Test func theExamplesAreValidCommands() throws {
        // Each example parses as the `lilt` command would parse it.
        let start = ShellLine.examples[0]
        let arguments = ["activity", "start", "build", "--title", "Building", "--symbol", "hammer.fill", "--progress", "0.4"]
        #expect(start.text == "lilt " + arguments.map { $0 == "Building" ? "\"Building\"" : $0 }.joined(separator: " "))
        let parsed = try CommandLineOptions.parse(arguments)
        try parsed.checkOptions()
        var sent: [String] = []
        try ActivityCommand.run(action: "start", id: "build", options: parsed.options, now: Date()) { sent.append($0) }
        #expect(sent.count == 1)
    }

    @Test func theInstallLineWorksOnAFreshMac() {
        let line = ShellLine.install(cliPath: "/Applications/Lilt.app/Contents/Helpers/lilt")
        #expect(line.text == "sudo mkdir -p /usr/local/bin && sudo ln -sf '/Applications/Lilt.app/Contents/Helpers/lilt' /usr/local/bin/lilt")
        // The path is one word whatever it holds.
        #expect(ShellLine.quoted("/Users/me/My Apps/Lilt.app") == "'/Users/me/My Apps/Lilt.app'")
        #expect(ShellLine.quoted("/Users/o'neil/Lilt.app") == "'/Users/o'\\''neil/Lilt.app'")
    }

    @Test func theQuotedPathSurvivesTheShell() throws {
        // What the shell makes of the quoted word is the path itself, spaces and quotes included.
        for path in ["/Applications/Lilt.app/Contents/Helpers/lilt", "/Users/me/My Apps/Lilt $HOME `x`.app", "/Users/o'neil/Lilt.app"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "printf %s \(ShellLine.quoted(path))"]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            process.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(output == path)
        }
    }
}
