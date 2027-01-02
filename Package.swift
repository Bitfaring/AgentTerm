// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AgentTerm",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [
        .library(name: "AgentTermProtocol", targets: ["AgentTermProtocol"]),
        .library(name: "AgentTermClient", targets: ["AgentTermClient"]),
        .library(name: "AgentTermTerminal", targets: ["AgentTermTerminal"]),
        .library(name: "AgentTermReader", targets: ["AgentTermReader"]),
        .library(name: "AgentTermTelemetry", targets: ["AgentTermTelemetry"]),
        .library(name: "AgentTermFirebase", targets: ["AgentTermFirebase"]),
        .library(name: "AgentTermHost", targets: ["AgentTermHost"]),
        .executable(name: "agenttermd", targets: ["agenttermd"]),
        .executable(name: "AgentTermMac", targets: ["AgentTermMac"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
        // GitHub's Markdown as HTML, for the iPhone's reader of files.
        .package(url: "https://github.com/swiftlang/swift-cmark", from: "0.4.0"),
        // Usage statistics and crash reports, in released builds only, and
        // only what the user allows. See clients/Sources/AgentTermTelemetry.
        .package(url: "https://github.com/firebase/firebase-ios-sdk.git", from: "13.1.0"),
    ],
    targets: [
        // Wire protocol shared by the host daemon and every client (macOS, iOS).
        .target(name: "AgentTermProtocol", path: "clients/Sources/AgentTermProtocol"),
        // WebSocket client used by the macOS app and, later, the iOS app.
        .target(name: "AgentTermClient", dependencies: ["AgentTermProtocol"], path: "clients/Sources/AgentTermClient"),
        // Terminal emulator view bound to a session, shared by the macOS and iOS apps.
        .target(
            name: "AgentTermTerminal",
            dependencies: [
                "AgentTermProtocol",
                // The iPhone's emulator and view; the Mac has its own, in Mac/.
                .product(name: "SwiftTerm", package: "SwiftTerm", condition: .when(platforms: [.iOS])),
                .target(name: "GhosttyVt", condition: .when(platforms: [.macOS])),
            ],
            path: "clients/Sources/AgentTermTerminal"
        ),
        // The page the iPhone reads a computer's Markdown or picture in.
        .target(
            name: "AgentTermReader",
            dependencies: [.product(name: "cmark-gfm", package: "swift-cmark"), .product(name: "cmark-gfm-extensions", package: "swift-cmark")],
            path: "clients/Sources/AgentTermReader"
        ),
        // What the apps may report about their use, and the user's choices
        // about it. No service is linked here; the apps plug one in.
        .target(name: "AgentTermTelemetry", path: "clients/Sources/AgentTermTelemetry"),
        // Firebase behind it. "Core" is Analytics without the advertising
        // identifier, which AgentTerm has no use for.
        .target(
            name: "AgentTermFirebase",
            dependencies: [
                "AgentTermProtocol",
                "AgentTermTelemetry",
                .product(name: "FirebaseAnalyticsCore", package: "firebase-ios-sdk"),
                .product(name: "FirebaseCrashlytics", package: "firebase-ios-sdk"),
            ],
            path: "clients/Sources/AgentTermFirebase"
        ),
        // Starts a program on a pseudo terminal. C, because it needs fork().
        .target(name: "CAgentTermPTY", path: "clients/Sources/CAgentTermPTY"),
        // macOS only: PTY ownership, session management, WebSocket server.
        .target(
            name: "AgentTermHost",
            dependencies: ["AgentTermProtocol", "CAgentTermPTY", "GhosttyVt"],
            path: "clients/Sources/AgentTermHost"
        ),
        // The terminal emulator that keeps each session's screen on the host:
        // Ghostty's own build. The checksum is the one in the SHA256SUMS
        // beside it; it changes together with the version.
        .binaryTarget(
            name: "GhosttyVt",
            url: "https://release.files.ghostty.org/libghostty-vt/1.1.0/ghostty-vt-1.1.0.xcframework.zip",
            checksum: "b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a"
        ),
        .executableTarget(name: "agenttermd", dependencies: ["AgentTermHost", "AgentTermClient"], path: "clients/Sources/agenttermd"),
        .executableTarget(
            name: "AgentTermMac",
            dependencies: [
                "AgentTermClient",
                "AgentTermFirebase",
                "AgentTermHost",
                "AgentTermTelemetry",
                "AgentTermTerminal",
            ],
            path: "clients/mac/AgentTermMac",
            // Firebase's Objective-C categories are only found with this.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-ObjC"])]
        ),
        .testTarget(name: "AgentTermProtocolTests", dependencies: ["AgentTermProtocol"], path: "clients/Tests/AgentTermProtocolTests"),
        .testTarget(name: "AgentTermReaderTests", dependencies: ["AgentTermReader"], path: "clients/Tests/AgentTermReaderTests"),
        .testTarget(name: "AgentTermTelemetryTests", dependencies: ["AgentTermTelemetry"], path: "clients/Tests/AgentTermTelemetryTests"),
        .testTarget(
            name: "AgentTermHostTests",
            dependencies: ["AgentTermHost", "AgentTermClient", "CAgentTermPTY", .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "clients/Tests/AgentTermHostTests"
        ),
        .testTarget(name: "AgentTermTerminalTests", dependencies: ["AgentTermTerminal"], path: "clients/Tests/AgentTermTerminalTests"),
        // The Mac app driven through accessibility against a host of its own.
        // Skipped unless run through scripts/test/test-mac.sh.
        .testTarget(
            name: "AgentTermMacUITests",
            dependencies: ["AgentTermClient", "AgentTermProtocol"],
            path: "clients/mac/Tests/AgentTermMacUITests"
        ),
    ]
)
