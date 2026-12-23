// swift-tools-version: 6.0
import PackageDescription

// The Rust core is built first, by Cargo: scripts/run-mac.sh does both. AGENTTERM_CORE names the
// folder that holds libagentterm_swift.a when it is not that of a debug build.
let core = Context.environment["AGENTTERM_CORE"] ?? "\(Context.packageDirectory)/../../target/debug"

let package = Package(
    name: "AgentTerm",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AgentTermMac", targets: ["AgentTermMac"])],
    targets: [
        .systemLibrary(name: "AgentTermCore", path: "bridge/include"),
        // What the Mac app shares with the iPhone app that is planned.
        .target(
            name: "AgentTermKit",
            dependencies: ["AgentTermCore"],
            linkerSettings: [.unsafeFlags(["-L", core]), .linkedLibrary("agentterm_swift")]
        ),
        .executableTarget(name: "AgentTermMac", dependencies: ["AgentTermKit"]),
        .testTarget(name: "AgentTermMacTests", dependencies: ["AgentTermMac", "AgentTermKit"]),
    ]
)
