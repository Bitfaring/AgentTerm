import AgentTermProtocol
import XCTest

/// How the iPhone lists a computer's sessions.
final class SessionArrangementTests: XCTestCase {
    private func session(_ id: SessionID, in folder: String = "/code", agent: String? = "claude") -> SessionInfo {
        var info = SessionInfo(id: id, title: "\(id)", cwd: folder, size: .default, createdAt: Date(timeIntervalSince1970: TimeInterval(id)))
        info.agent = agent
        return info
    }

    private func arrangement(_ sessions: [SessionInfo], order: [SessionInfo] = []) -> SessionArrangement {
        var layout = TabLayout()
        layout.sync(with: order.map(\.layoutID))
        return SessionArrangement(sessions: sessions, layout: layout)
    }

    /// TABS-1: agents and shells at one level, in the order of the
    /// computer's tabs, whatever kind each is and whichever folder it runs in.
    func testAgentsAndShellsAreListedAtOneLevelInTheOrderOfTheTabs() {
        let sessions = [session(1, agent: nil), session(2, in: "/other"), session(3, agent: nil), session(4)]
        let arranged = arrangement(sessions, order: [sessions[3], sessions[0], sessions[1], sessions[2]])
        XCTAssertEqual(arranged.ordered.map(\.id), [4, 1, 2, 3])
    }

    func testASessionTheLayoutHasNotHeardOfIsListedLast() {
        let sessions = [session(1), session(2, agent: nil), session(3)]
        XCTAssertEqual(arrangement(sessions, order: [sessions[2]]).ordered.map(\.id), [3, 1, 2])
    }

    func testASessionMovesOnlyWhereThereIsAPlace() {
        let sessions = [session(1), session(2, agent: nil), session(3)]
        let arranged = arrangement(sessions, order: sessions)
        XCTAssertNil(arranged.moving(sessions[0], by: -1, among: sessions))
        XCTAssertNil(arranged.moving(sessions[2], by: 1, among: sessions))
        XCTAssertEqual(arranged.moving(sessions[0], by: 1, among: sessions)?.order, [sessions[1], sessions[0], sessions[2]].map(\.layoutID))
        XCTAssertEqual(arranged.moving(sessions[2], by: -1, among: sessions)?.order, [sessions[0], sessions[2], sessions[1]].map(\.layoutID))
    }

    /// HOME-3: what waits for the user is listed above, so a session moves
    /// past the one it is seen under, not past one that is not there.
    func testASessionMovesPastTheOneItIsSeenUnder() {
        let sessions = [session(1), session(2), session(3)]
        let shown = [sessions[0], sessions[2]]
        XCTAssertEqual(arrangement(sessions, order: sessions).moving(sessions[2], by: -1, among: shown)?.order, [sessions[2], sessions[0], sessions[1]].map(\.layoutID))
    }
}
