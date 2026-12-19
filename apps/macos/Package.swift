// swift-tools-version: 6.0
import PackageDescription
import Foundation

// The Rust core, built by scripts/build-macos.sh (cargo build --release -p at-ffi).
let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let coreLibDir = packageDir.appendingPathComponent("../../core/target/release").standardized.path

let package = Package(
    name: "AgentTerm",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CAtFFI", path: "Sources/CAtFFI"),
        .executableTarget(
            name: "AgentTerm",
            dependencies: ["CAtFFI"],
            path: "Sources/AgentTerm",
            swiftSettings: [.swiftLanguageMode(.v6)],
            linkerSettings: [
                .unsafeFlags(["-L", coreLibDir, "-Xlinker", "-dead_strip"]),
                .linkedLibrary("at_ffi"),
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreText"),
            ]
        ),
    ]
)
