// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "lilt-probe",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "lilt-probe", path: "Sources/lilt-probe"),
        // Pure checks only (scenario validation, sampling coverage); nothing here posts input.
        .testTarget(
            name: "lilt-probeTests",
            dependencies: ["lilt-probe"],
            path: "Tests/lilt-probeTests",
            // As in the root package: with only the Command Line Tools, the build backend sometimes
            // compiles tests without the Testing macro plugin; naming its folder makes it deterministic.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
    ],
    swiftLanguageModes: [.v5]
)
