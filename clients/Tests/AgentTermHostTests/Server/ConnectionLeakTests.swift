import AgentTermHost
import AgentTermProtocol
import XCTest

@testable import AgentTermClient

/// PERF-23 (#374): an app makes a connection anew each time one is lost, and
/// the one before it goes, with the messages it brought.
final class ConnectionLeakTests: XCTestCase {
    private let token = "test-token-0123456789abcdef0123456789"

    private func wait(_ timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testAConnectionGoesOnceItIsClosed() throws {
        let host = HostServer(configuration: .init(port: 0, token: token, listenOnTailscale: false, detectAgents: { [] }))
        let port = try host.start()
        defer { host.stop() }
        weak var left: AgentTermConnection?
        var isWelcome = false, isClosed = false
        autoreleasepool {
            let connection = AgentTermConnection(host: "127.0.0.1", port: port, token: token, clientName: "leak")
            connection.onMessage = { if case .welcome = $0 { isWelcome = true } }
            connection.onState = { if case .closed = $0 { isClosed = true } }
            connection.connect()
            wait(10) { isWelcome }
            XCTAssertTrue(isWelcome)
            connection.close()
            wait(5) { isClosed }
            left = connection
        }
        wait(5) { left == nil }
        XCTAssertNil(left, "the closed connection is still held")
    }
}
