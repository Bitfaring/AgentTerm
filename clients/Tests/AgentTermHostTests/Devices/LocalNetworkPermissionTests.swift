import AgentTermHost
import AgentTermProtocol
import Network
import XCTest

@testable import AgentTermClient

/// PAIR-15: the system holds a connection back while it asks whether the app
/// may use the local network. A port nothing listens on yet stands in for
/// that: the connection waits in the same state.
final class LocalNetworkPermissionTests: XCTestCase {
    private let token = "test-token-0123456789abcdef0123456789"
    private var client: AgentTermConnection!
    private var server: HostServer?
    private var closed: [String?] = []
    private var welcomed = false

    override func tearDown() {
        client?.close()
        server?.stop()
    }

    private func connect(to port: UInt16, asked: @escaping () -> Bool, timeout: TimeInterval = 20) {
        client = AgentTermConnection(host: "127.0.0.1", port: port, token: token, clientName: "asked")
        client.asksForLocalNetwork = { _ in asked() }
        client.permissionTimeout = timeout
        client.onState = { [weak self] in if case .closed(let reason) = $0 { self?.closed.append(reason) } }
        client.onMessage = { [weak self] in if case .welcome = $0 { self?.welcomed = true } }
        client.connect()
    }

    /// A port that was free a moment ago.
    private func freePort() throws -> UInt16 {
        let host = HostServer(configuration: .init(port: 0, token: token, listenOnTailscale: false, detectAgents: { [] }))
        defer { host.stop() }
        return try host.start()
    }

    private func wait(_ timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testItGoesOnOnceTheUserAllowsIt() throws {
        let port = try freePort()
        connect(to: port, asked: { true })
        // The question is on screen: before, the connection was closed here.
        wait(1.5) { !closed.isEmpty }
        XCTAssertEqual(closed, [], "closed while the user was still being asked")
        let host = HostServer(configuration: .init(port: port, token: token, listenOnTailscale: false, detectAgents: { [] }))
        server = host
        try host.start()
        wait(15) { welcomed }
        XCTAssertTrue(welcomed, "not connected once it was allowed")
        XCTAssertEqual(closed, [])
    }

    func testARefusalIsSaidWithWhereToAllowIt() throws {
        connect(to: try freePort(), asked: { true }, timeout: 1)
        wait(10) { !closed.isEmpty }
        XCTAssertEqual(closed, [AgentTermConnection.localNetworkNotAllowed])
    }

    /// A Mac that is off is still said at once.
    func testAMacThatIsNotThereIsNotWaitedFor() throws {
        connect(to: try freePort(), asked: { false })
        wait(5) { !closed.isEmpty }
        XCTAssertEqual(closed.count, 1)
        XCTAssertNotEqual(closed.first, AgentTermConnection.localNetworkNotAllowed)
    }
}
