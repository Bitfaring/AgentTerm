import AgentTermClient
import AgentTermHost
import AgentTermProtocol
import XCTest

/// REMOTE-34 (#289): a message a client sends that is larger than a frame
/// may be goes in pieces and is joined by the host, as the host's own large
/// messages are (#21): a long text pasted into a message arrives whole, and
/// the connection is not lost.
final class LargeMessagesTests: XCTestCase {
    private let token = "test-token-0123456789abcdef0123456789"

    private var server: HostServer!
    private var port: UInt16 = 0

    override func setUpWithError() throws {
        server = HostServer(configuration: .init(port: 0, token: token, listenOnTailscale: false, detectAgents: { [] }))
        port = try server.start()
    }

    override func tearDown() { server.stop() }

    private func waitUntil(_ what: String, timeout: TimeInterval = 30, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)")
    }

    /// A connected client and what it was sent.
    private func connect() -> (AgentTermConnection, () -> [ServerMessage], () -> Bool) {
        let client = AgentTermConnection(host: "127.0.0.1", port: port, credential: .token(token), clientName: "mac")
        var messages: [ServerMessage] = []
        var closed = false
        client.onMessage = { messages.append($0) }
        client.onState = { if case .closed = $0 { closed = true } }
        client.connect()
        waitUntil("welcome") { messages.contains { if case .welcome = $0 { return true } else { return false } } }
        return (client, { messages }, { closed })
    }

    /// 6 MB, more than the 4 MB a frame may be: the host answers with all of
    /// what it was sent.
    func testAMessageOfMoreThanFourMegabytesArrivesWhole() throws {
        let (client, messages, closed) = connect()
        defer { client.close() }
        let line = "/" + String(repeating: "đây là một dòng dài ", count: 4)
        let path = String(repeating: line, count: 6 * 1024 * 1024 / line.utf8.count + 1)
        XCTAssertGreaterThan(path.utf8.count, 6 * 1024 * 1024)
        client.send(.addFolder(path: path))
        waitUntil("the answer") { closed() || messages().contains { if case .error = $0 { return true } else { return false } } }
        XCTAssertFalse(closed(), "the connection was lost")
        XCTAssertTrue(messages().contains(.error("not a folder: \(path)")), "what arrived is not what was sent")
    }

    /// A message larger than the host joins is refused in words, its
    /// pieces left, and the connection goes on.
    func testAMessageLargerThanTheHostJoinsIsRefusedInWords() throws {
        let (client, messages, closed) = connect()
        defer { client.close() }
        let text = String(repeating: "x", count: MessageParts.largestFromAClient + 1024)
        client.send(.addFolder(path: text))
        client.send(.listDirectory(path: "/"))
        waitUntil("refused, then answered", timeout: 60) { closed() || messages().contains { if case .directory = $0 { return true } else { return false } } }
        XCTAssertFalse(closed(), "the connection was lost")
        XCTAssertTrue(messages().contains(.error(HostErrorWords.tooLargeMessage)), "not refused in words")
        XCTAssertEqual(HostErrorWords.words(for: HostErrorWords.tooLargeMessage), HostErrorWords.tooLarge)
    }
}
