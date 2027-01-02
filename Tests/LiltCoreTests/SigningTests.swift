import Foundation
import Testing

/// The scripts that sign Lilt and that stop a release without a certificate. No test needs a certificate: where one
/// matters, a stand-in for `codesign` writes down what it was asked for.
@Suite("Signing the app")
struct SigningTests {
    private static let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts")

    /// A bundle with the parts that Lilt has, in a folder of its own.
    private final class Bundle {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-sign-\(UUID().uuidString)")
        var app: URL { folder.appendingPathComponent("Lilt.app") }
        var parts: [URL] { ["", "Contents/Helpers/lilt", "Contents/Helpers/LiltMediaBridge.app"].map { $0.isEmpty ? app : app.appendingPathComponent($0) } + liltlets }
        var liltlets: [URL] { ["world-clock", "connection"].map { app.appendingPathComponent("Contents/Resources/Liltlets/\($0)/\($0)") } }

        init() throws {
            for (bundle, name, id) in [("Lilt.app", "Lilt", "dev.lilt.test"), ("Lilt.app/Contents/Helpers/LiltMediaBridge.app", "LiltMediaBridge", "com.apple.lilt.media-bridge")] {
                let contents = folder.appendingPathComponent(bundle).appendingPathComponent("Contents")
                try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/\(name)").path)
                try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": name, "CFBundlePackageType": "APPL"], format: .xml, options: 0)
                    .write(to: contents.appendingPathComponent("Info.plist"))
            }
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/Helpers/lilt").path)
            for liltlet in liltlets {
                try FileManager.default.createDirectory(at: liltlet.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: liltlet.path)
            }
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        /// Puts a `codesign` before the real one. It writes its arguments down, one call to a line, and answers every
        /// question about a requirement with `requirement`.
        func standIn(requirement: String) throws -> (path: String, calls: () throws -> [String]) {
            let bin = folder.appendingPathComponent("bin"), log = folder.appendingPathComponent("calls")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let script = bin.appendingPathComponent("codesign")
            try Data("#!/bin/sh\n(IFS='|'; echo \"$*\") >> '\(log.path)'\ncase $1 in -d) echo '\(requirement)' ;; esac\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return (bin.path + ":/usr/bin:/bin", { try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init) })
        }
    }

    private func run(_ script: String, _ app: URL, _ environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = Self.scripts.appendingPathComponent(script)
        process.arguments = [app.path]
        // What is set on the Mac that runs the tests is not for them.
        process.environment = ["PATH": "/usr/bin:/bin"].merging(environment) { $1 }
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    @Test(arguments: [[:], ["LILT_SIGN_IDENTITY": ""]])
    func withoutACertificateTheSignatureIsAdHocAndNoRelease(environment: [String: String]) throws {
        let bundle = try Bundle()
        let signed = try run("sign-app.sh", bundle.app, environment)
        #expect(signed.status == 0, "\(signed.output)")
        let check = try run("check-release.sh", bundle.app)
        #expect(check.status == 1)
        #expect(check.output.contains("LILT_SIGN_IDENTITY") && !check.output.contains("invalid"), "\(check.output)")
    }

    /// The app comes last, since its signature covers the helpers.
    @Test func withACertificateEveryPartIsSignedWithIt() throws {
        let bundle = try Bundle(), codesign = try bundle.standIn(requirement: "")
        let signed = try run("sign-app.sh", bundle.app, ["PATH": codesign.path, "LILT_SIGN_IDENTITY": "Lilt Releases", "LILT_SIGN_KEYCHAIN": "/a folder/lilt.keychain-db"])
        #expect(signed.status == 0, "\(signed.output)")
        let how = "--force|--sign|Lilt Releases|--keychain|/a folder/lilt.keychain-db|--identifier"
        #expect(try codesign.calls() == [
            "\(how)|com.apple.lilt.media-bridge|\(bundle.parts[2].path)",
            "\(how)|dev.lilt.cli|\(bundle.parts[1].path)",
            "\(how)|dev.lilt.liltlet.connection|\(bundle.liltlets[1].path)",
            "\(how)|dev.lilt.liltlet.world-clock|\(bundle.liltlets[0].path)",
            "\(how)|dev.lilt.test|\(bundle.parts[0].path)",
        ])
    }

    /// What macOS remembers a permission for. Every Lilt that is released has to say the same.
    private static let released = #"designated => identifier "dev.lilt.Lilt" and certificate leaf = H"389b7472cd4864d8ba1c8983d843fd6d321c90a1""#

    @Test func aReleaseSignedWithTheReleaseCertificatePasses() throws {
        let bundle = try Bundle(), codesign = try bundle.standIn(requirement: Self.released)
        let check = try run("check-release.sh", bundle.app, ["PATH": codesign.path])
        #expect(check.status == 0, "\(check.output)")
        // The helpers too: a part that is signed ad hoc is another program to macOS after an update.
        #expect(try codesign.calls().filter { $0.hasPrefix("-d|") } == bundle.parts.map { "-d|-r-|\($0.path)" })
    }

    /// It would be a new app to macOS, and the permissions would be gone as with an ad hoc signature.
    @Test(arguments: [
        #"designated => identifier "dev.lilt.Lilt" and certificate leaf = H"0123456789abcdef0123456789abcdef01234567""#,
        released + #" or certificate leaf = H"0123456789abcdef0123456789abcdef01234567""#,
        #"designated => identifier "389b7472cd4864d8ba1c8983d843fd6d321c90a1" and anchor apple generic"#,
        "",
    ])
    func aReleaseSignedWithAnotherCertificateIsStopped(requirement: String) throws {
        let bundle = try Bundle(), codesign = try bundle.standIn(requirement: requirement)
        let check = try run("check-release.sh", bundle.app, ["PATH": codesign.path])
        #expect(check.status == 1)
        #expect(check.output.contains("389b7472cd4864d8ba1c8983d843fd6d321c90a1"), "\(check.output)")
    }

    /// Nobody gets a signature that is not the one that was asked for.
    @Test func aCertificateThatIsNotThereStopsTheBuild() throws {
        let bundle = try Bundle()
        let signed = try run("sign-app.sh", bundle.app, ["LILT_SIGN_IDENTITY": "No certificate has this name \(UUID().uuidString)"])
        #expect(signed.status != 0)
        #expect(signed.output.contains("no identity found"), "\(signed.output)")
    }
}
