import AgentTermProtocol
import XCTest

/// How the iPhone lists a Mac's sessions.
final class SessionArrangementTests: XCTestCase {
    private func session(_ id: SessionID, in folder: String = "/code", agent: String? = "claude") -> SessionInfo {
        var info = SessionInfo(id: id, title: "\(id)", cwd: folder, size: .default, createdAt: Date(timeIntervalSince1970: TimeInterval(id)))
        info.agent = agent
        return info
    }

    private func arrangement(_ sessions: [SessionInfo], order: [SessionInfo] = [], folders: [String] = ["/code"]) -> SessionArrangement {
        var layout = TabLayout()
        layout.sync(with: order.map(\.layoutID))
        return SessionArrangement(sessions: sessions, layout: layout, folders: folders)
    }

    /// TABS-1: agents and shells at one level, in the order of the Mac's
    /// strip, whatever kind each is.
    func testAgentsAndShellsAreListedAtOneLevelInTheOrderOfTheTabs() throws {
        let sessions = [session(1, agent: nil), session(2), session(3, agent: nil), session(4)]
        let arranged = arrangement(sessions, order: [sessions[3], sessions[0], sessions[1], sessions[2]])
        XCTAssertEqual(arranged.sessions(in: try XCTUnwrap(arranged.groups.first)).map(\.id), [4, 1, 2, 3])
    }

    func testASessionTheLayoutHasNotHeardOfIsListedLast() throws {
        let sessions = [session(1), session(2, agent: nil), session(3)]
        let arranged = arrangement(sessions, order: [sessions[2]])
        XCTAssertEqual(arranged.sessions(in: try XCTUnwrap(arranged.groups.first)).map(\.id), [3, 1, 2])
    }

    func testASessionMovesOnlyWhereThereIsAPlace() throws {
        let sessions = [session(1), session(2, agent: nil), session(3, in: "/other")]
        let arranged = arrangement(sessions, order: sessions, folders: ["/code", "/other"])
        let group = arranged.groups[0]
        XCTAssertNil(arranged.moving(sessions[0], by: -1, in: group))
        XCTAssertNil(arranged.moving(sessions[1], by: 1, in: group), "a session moved among those of another folder")
        XCTAssertEqual(arranged.moving(sessions[0], by: 1, in: group)?.order.prefix(2), [sessions[1].layoutID, sessions[0].layoutID])
        XCTAssertEqual(arranged.moving(sessions[1], by: -1, in: group)?.order.prefix(2), [sessions[1].layoutID, sessions[0].layoutID])
    }

    func testSessionsOutsideTheListedFoldersAreShownToo() {
        let arranged = arrangement([session(1, in: "/b"), session(2, in: "/a")])
        XCTAssertEqual(arranged.groups.map(\.path), ["/code", "/a", "/b"])
        XCTAssertEqual(arrangement([], folders: []).groups.map(\.name), ["Home"])
    }
}
