import AgentTermProtocol
import XCTest

/// How the iPhone lists a Mac's sessions.
final class SessionArrangementTests: XCTestCase {
    private func session(_ id: SessionID, in folder: String = "/code", agent: String? = "claude", openedBy: SessionID? = nil) -> SessionInfo {
        var info = SessionInfo(id: id, title: "\(id)", cwd: folder, size: .default, createdAt: Date(timeIntervalSince1970: TimeInterval(id)))
        info.agent = agent
        info.openedBy = openedBy
        return info
    }

    private func arrangement(_ sessions: [SessionInfo], order: [SessionInfo] = [], folders: [String] = ["/code"]) -> SessionArrangement {
        var layout = TabLayout()
        layout.sync(with: order.map(\.layoutID))
        return SessionArrangement(sessions: sessions, layout: layout, folders: folders)
    }

    private func names(_ items: [SessionItem]) -> [String] {
        items.map { item in
            switch item {
            case .session(let info): return "agent \(info.id)"
            case .part(let agent, _): return "part of \(agent)"
            case .shell(let info): return "its shell \(info.id)"
            case .heading(_, let count): return "\(count) shells"
            case .userShell(let info): return "shell \(info.id)"
            }
        }
    }

    func testAnAgentHasItsShellsUnderItAndTheUsersComeLast() throws {
        let sessions = [session(1, agent: nil), session(2), session(3, agent: nil, openedBy: 2), session(4)]
        let arranged = arrangement(sessions, order: [sessions[3], sessions[1]])
        let group = try XCTUnwrap(arranged.groups.first)
        XCTAssertEqual(names(arranged.items(for: group)), ["agent 4", "agent 2", "part of 2", "its shell 3", "1 shells", "shell 1"])
        XCTAssertEqual(arranged.shells(of: 2).map(\.id), [3])
    }

    func testAnAgentTheLayoutHasNotHeardOfIsListed() throws {
        let sessions = [session(1), session(2)]
        let arranged = arrangement(sessions, order: [sessions[1]])
        XCTAssertEqual(names(arranged.items(for: try XCTUnwrap(arranged.groups.first))), ["agent 2", "agent 1"])
    }

    /// #129: opened from a shell an agent was typed in, it is the user's.
    func testAShellOpenedFromAShellIsTheUsers() throws {
        let arranged = arrangement([session(1, agent: nil), session(2, agent: nil, openedBy: 1)])
        XCTAssertEqual(names(arranged.items(for: try XCTUnwrap(arranged.groups.first))), ["2 shells", "shell 1", "shell 2"])
        XCTAssertEqual(arranged.shells(of: 1).count, 0)
    }

    func testAnAgentMovesOnlyWhereThereIsAPlace() throws {
        let sessions = [session(1), session(2), session(3, in: "/other")]
        let arranged = arrangement(sessions, order: sessions, folders: ["/code", "/other"])
        let group = arranged.groups[0]
        XCTAssertNil(arranged.moving(sessions[0], by: -1, in: group))
        XCTAssertNil(arranged.moving(sessions[1], by: 1, in: group), "an agent moved among those of another folder")
        XCTAssertEqual(arranged.moving(sessions[0], by: 1, in: group)?.order.prefix(2), [sessions[1].layoutID, sessions[0].layoutID])
        XCTAssertEqual(arranged.moving(sessions[1], by: -1, in: group)?.order.prefix(2), [sessions[1].layoutID, sessions[0].layoutID])
    }

    func testSessionsOutsideTheListedFoldersAreShownToo() {
        let arranged = arrangement([session(1, in: "/b"), session(2, in: "/a")])
        XCTAssertEqual(arranged.groups.map(\.path), ["/code", "/a", "/b"])
        XCTAssertEqual(arrangement([], folders: []).groups.map(\.name), ["Home"])
    }
}
