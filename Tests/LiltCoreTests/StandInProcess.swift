import Foundation
import Testing

/// A live process under a name of the test's choice, so the command's process lookup has
/// something real to find.
enum StandInProcess {
    /// A small program built under a temporary `name` and run. Its file is deleted while it runs
    /// when `unlinked`, as an update that replaces an app does. It is compiled here because macOS
    /// kills a copy of one of its own tools as soon as it starts.
    static func run(named name: String, unlinked: Bool = false, _ body: (Process) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-named-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent(name)
        let source = root.appendingPathComponent("echo.c")
        try "#include <unistd.h>\nint main(void) { char c; while (read(0, &c, 1) == 1) write(1, &c, 1); return 0; }\n"
            .write(to: source, atomically: true, encoding: .utf8)
        let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path, source.path])
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        // A process whose file goes before it has loaded dies. One that echoes has loaded.
        input.fileHandleForWriting.write(Data("!".utf8))
        try #require(output.fileHandleForReading.availableData == Data("!".utf8))
        if unlinked { try FileManager.default.removeItem(at: executable) }
        try body(process)
    }
}
