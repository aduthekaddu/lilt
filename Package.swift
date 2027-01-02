// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lilt",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Lilt", targets: ["Lilt"]),
        .executable(name: "LiltCLI", targets: ["LiltCLI"]),
        .executable(name: "LiltMediaBridge", targets: ["LiltMediaBridge"]),
        .executable(name: "WorldClock", targets: ["WorldClock"]),
        .executable(name: "Connection", targets: ["Connection"]),
        // For a Liltlet written in Swift, see docs/liltlets.md.
        .library(name: "LiltletKit", targets: ["LiltletKit"]),
    ],
    targets: [
        .target(name: "LiltletKit", path: "Sources/LiltletKit"),
        .target(name: "LiltCore", dependencies: ["LiltletKit"], path: "Sources/LiltCore"),
        .executableTarget(
            name: "Lilt",
            dependencies: ["LiltCore", "LiltletKit"],
            path: "Sources/Lilt",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "LiltMediaBridge",
            dependencies: ["LiltCore"],
            path: "Sources/LiltMediaBridge",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "LiltCLI",
            dependencies: ["LiltCore", "LiltletKit"],
            path: "Sources/lilt-cli",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The Liltlets that come with Lilt. scripts/build-app.sh puts each beside its liltlet.json.
        .executableTarget(name: "WorldClock", dependencies: ["LiltletKit"], path: "Liltlets/world-clock", exclude: ["liltlet.json"]),
        .executableTarget(name: "Connection", dependencies: ["LiltletKit"], path: "Liltlets/connection", exclude: ["liltlet.json"]),
        .testTarget(
            name: "LiltCoreTests",
            // LiltCLI is built with the tests: the command-boundary tests run the executable.
            dependencies: ["LiltCore", "LiltCLI", "LiltletKit", "WorldClock", "Connection"],
            path: "Tests/LiltCoreTests",
            // With only the Command Line Tools installed, the new build backend sometimes
            // compiles tests without the Testing macro plugin. Naming its folder makes the
            // build deterministic; the flag is a search path, so it is inert elsewhere.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
        // The app's own types: how its observable state reaches the views, and the Now Playing
        // source feeding the island. Same plugin path as above.
        .testTarget(
            name: "LiltTests",
            dependencies: ["Lilt", "LiltCore", "LiltletKit", "WorldClock", "Connection"],
            path: "Tests/LiltTests",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"]),
            ]
        ),
    ]
)
