import XCTest

@testable import AgentTermProtocol

final class SessionHandoffTests: XCTestCase {
    private func session(_ id: SessionID, startedAt: TimeInterval) -> SessionInfo {
        SessionInfo(id: id, title: "zsh", cwd: "/", size: .default, createdAt: Date(timeIntervalSince1970: startedAt))
    }

    /// HANDOFF-1: the session is found again on the other device, and never
    /// another one that got its number after the host was started anew.
    func testItNamesOneSession() throws {
        let sent = SessionHandoff(mac: "Studio", session: session(3, startedAt: 1000))
        let received = try XCTUnwrap(SessionHandoff(sent.userInfo))
        XCTAssertEqual(received, sent)
        XCTAssertEqual(received.session(in: [session(2, startedAt: 1000), session(3, startedAt: 1000)])?.id, 3)
        XCTAssertNil(received.session(in: [session(3, startedAt: 2000)]))
    }

    func testWhatIsNotOneIsRefused() {
        XCTAssertNil(SessionHandoff(nil))
        XCTAssertNil(SessionHandoff(["mac": "Studio"]))
        XCTAssertNil(SessionHandoff(["mac": "Studio", "session": "p:/Users/x"]))
    }
}
