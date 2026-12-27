import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// What a host does to a file of its state folder that it cannot read
/// (review of 2026-11-22, #273). Everything is in a folder of the test's
/// own; nothing under the real Application Support is read, written or
/// removed here.
final class ReviewSubHostStateTests: XCTestCase {
    private var root: URL!
    /// `AGENTTERM_STATE_DIR` as the tests were run with it.
    private var given: String?

    /// What is started here has the test's folder for its state folder.
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentterm-review-state-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        given = ProcessInfo.processInfo.environment["AGENTTERM_STATE_DIR"]
        setenv("AGENTTERM_STATE_DIR", root.path, 1)
    }

    override func tearDown() {
        if let given { setenv("AGENTTERM_STATE_DIR", given, 1) } else { unsetenv("AGENTTERM_STATE_DIR") }
        try? FileManager.default.removeItem(at: root)
    }

    /// Whether a file of the folder still holds these bytes: the file
    /// itself, or a copy the host put aside.
    private func kept(_ data: Data, in folder: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { FileManager.default.contents(atPath: folder.appendingPathComponent($0).path) == data }
    }

    // MARK: #273

    /// #273: a `devices.json` the host cannot read is not written over when
    /// the next device is paired.
    func testPairedDevicesThatCannotBeReadAreNotWrittenOver() throws {
        let file = root.appendingPathComponent("devices.json")
        let theirs = Data(#"[{"id":"d1","name":"iPhone","tokenHash":"abc","pairedAt":"of a later build"}]"#.utf8)
        try theirs.write(to: file)
        let registry = DeviceRegistry(localToken: "review-token-0123456789abcdef0123456789", file: file)
        let code = registry.createCode().code
        XCTAssertNotNil(registry.redeem(code: code, deviceName: "iPad"))
        let now = String(decoding: FileManager.default.contents(atPath: file.path) ?? Data(), as: UTF8.self)
        XCTAssertTrue(kept(theirs, in: root), "the paired devices that could not be read are gone; the file now holds \(now.count) bytes without “iPhone”: \(!now.contains("iPhone"))")
    }
}
