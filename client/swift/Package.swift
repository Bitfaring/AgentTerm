// swift-tools-version: 6.0
import PackageDescription

// The Rust core is built first, by Cargo: scripts/bundle-mac.sh does both, and the project in iOS too. AGENTTERM_CORE names the
// folder that holds libagentterm_swift.a when it is not that of a debug build.
let core = Context.environment["AGENTTERM_CORE"] ?? "\(Context.packageDirectory)/../../target/debug"

let package = Package(
    name: "AgentTerm",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AgentTermKit", targets: ["AgentTermKit"]),
        .executable(name: "AgentTermMac", targets: ["AgentTermMac"]),
    ],
    targets: [
        .systemLibrary(name: "AgentTermCore", path: "bridge/include"),
        // What the Mac app shares with the iPhone app, whose project is in iOS.
        .target(
            name: "AgentTermKit",
            dependencies: ["AgentTermCore"],
            linkerSettings: [.unsafeFlags(["-L", core], .when(platforms: [.macOS])), .linkedLibrary("agentterm_swift")]
        ),
        .executableTarget(name: "AgentTermMac", dependencies: ["AgentTermCore", "AgentTermKit"]),
        .testTarget(name: "AgentTermMacTests", dependencies: ["AgentTermMac", "AgentTermKit"]),
    ]
)
