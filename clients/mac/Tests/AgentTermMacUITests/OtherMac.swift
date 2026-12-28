import XCTest

/// A second host that stands in for another computer.
extension MacUITestCase {
    var otherState: URL { root.appendingPathComponent("other/state") }
    var otherHome: URL { root.appendingPathComponent("other/home") }
    var otherProject: URL { root.appendingPathComponent("other/work") }
    var otherPort: UInt16 { port + 200 }

    func startOtherMac() throws {
        for folder in [otherState, otherHome, otherProject] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: otherHome.appendingPathComponent("Sites/blog"), withIntermediateDirectories: true)
        try JSONEncoder().encode([otherProject.path]).write(to: otherState.appendingPathComponent("folders.json"))
        try startHost(state: otherState, home: otherHome, port: otherPort)
    }

    /// Pairs with the other Mac.
    func pair() {
        let link = pairingLink(state: otherState, port: otherPort, name: "Other Mac")
        XCTAssertFalse(link.isEmpty, "the other host gave no pairing link")
        app.choose("Pair with Another Computer…", from: .id("mac-switcher")) { app.exists(.id("pair-mac-link")) }
        app.write(link, into: .id("pair-mac-link"), confirm: true)
        wait("the other Mac to be on screen", timeout: 20) { self.app.first(.id("mac-switcher"))?.value == "Other Mac" }
    }

    func switchTo(_ name: String) {
        app.choose(name, from: .id("mac-switcher")) { app.first(.id("mac-switcher"))?.value == name }
    }
}
