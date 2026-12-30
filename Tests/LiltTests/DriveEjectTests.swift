import Foundation
import Testing
@testable import Lilt

@Suite("Ejecting a disk image", .serialized)
struct DriveEjectTests {
    private func hdiutil(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "hdiutil \(arguments[0]) failed")
        return data
    }

    @Test(arguments: ["APFS", "HFS+"])
    func ejectDetachesTheImage(format: String) throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let image = folder.appendingPathComponent("test.dmg")
        let volume = folder.appendingPathComponent("volume", isDirectory: true)
        func device() throws -> String? {
            let data = try hdiutil(["info", "-plist"])
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            let images = try #require(plist?["images"] as? [[String: Any]])
            guard let attached = images.first(where: { item in
                guard let path = item["image-path"] as? String else { return false }
                return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == image.path
            }) else { return nil }
            let entities = try #require(attached["system-entities"] as? [[String: Any]])
            return try #require(entities.first?["dev-entry"] as? String)
        }
        defer {
            do {
                if let disk = try device() { _ = try hdiutil(["detach", disk, "-force"]) }
                try files.removeItem(at: folder)
            } catch { Issue.record(error) }
        }
        _ = try hdiutil(["create", "-size", "100m", "-fs", format, "-volname", "LiltTest", image.path])
        _ = try hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path])
        try #require(try device() != nil)
        try DriveEject.eject(volume)
        #expect(try device() == nil)
    }
}
