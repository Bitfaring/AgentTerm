import AgentTermProtocol
import XCTest

final class WidgetSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(at: Date? = nil) -> WidgetSnapshot {
        let claude = AccountUsage(
            agent: "claude", showsRemaining: false,
            groups: [
                AccountUsageGroup(limits: [
                    AccountLimit(id: "5h", title: "5h limit", shortTitle: "5h", usedPercent: 80, resetsAt: now.addingTimeInterval(600)),
                    AccountLimit(id: "week", title: "Current week", shortTitle: "Week", usedPercent: 55, resetsAt: now.addingTimeInterval(9000)),
                    AccountLimit(id: "opus", title: "Current week (Opus)", shortTitle: "Opus", usedPercent: 10),
                ])
            ], fetchedAt: now)
        let codex = AccountUsage(
            agent: "codex", groups: [AccountUsageGroup(limits: [AccountLimit(id: "5h", title: "5h limit", shortTitle: "5h", usedPercent: 25)])], fetchedAt: now)
        return WidgetSnapshot(
            macID: "a", mac: "Studio", agents: AgentsStatus(working: 1), accounts: [.init(name: "Claude Code", usage: claude), .init(name: "Codex", usage: codex)],
            at: at ?? now)
    }

    /// WIDGET-1: each agent's first limits, in its own words; one that
    /// started over since says so, not a figure nobody told.
    func testTheLimitsAtAMoment() {
        let snapshot = snapshot()
        XCTAssertEqual(snapshot.limits(at: now).map(\.text), ["80% used", "55% used", "75% left"])
        XCTAssertEqual(snapshot.limits(at: now).map(\.filledPercent), [80, 55, 75], "the bar shows what the words count")
        XCTAssertEqual(snapshot.limits(at: now).map(\.agent), ["Claude Code", "Claude Code", "Codex"])
        XCTAssertEqual(snapshot.tightest(at: now)?.title, "5h")
        let later = now.addingTimeInterval(601)
        XCTAssertEqual(snapshot.limits(at: later).map(\.text), ["Reset", "55% used", "75% left"])
        XCTAssertEqual(snapshot.limits(at: later).first?.usedPercent, 0)
        XCTAssertEqual(snapshot.tightest(at: later)?.title, "Week")
    }

    /// WIDGET-4: an account whose service has not answered, or could not be
    /// asked, is shown by what its sessions recorded, as the band under
    /// their terminals shows it.
    func testLimitsTheServiceDidNotTellComeFromTheSessions() {
        func session(_ id: UInt32, _ agent: String?, _ limits: [UsageLimit]) -> SessionInfo {
            SessionInfo(id: id, title: "", cwd: "/", size: .default, createdAt: now, agent: agent, usage: SessionUsage(limits: limits))
        }
        let sessions = [
            session(1, "claude", [UsageLimit(windowMinutes: 300, usedPercent: 90, resetsAt: now.addingTimeInterval(-60))]),
            session(2, "claude", [UsageLimit(windowMinutes: 300, usedPercent: 12, resetsAt: now.addingTimeInterval(600)), UsageLimit(windowMinutes: 10080, usedPercent: 38, resetsAt: nil)]),
            session(3, "codex", [UsageLimit(windowMinutes: 300, usedPercent: 1, resetsAt: nil)]), session(4, nil, []), session(5, "agy", []),
        ]
        let codex = AccountUsage(
            agent: "codex", groups: [AccountUsageGroup(limits: [AccountLimit(id: "5h", title: "5h limit", shortTitle: "5h", usedPercent: 25)])], fetchedAt: now)
        let known = ["codex": codex, "claude": AccountUsage(agent: "claude", fetchedAt: now, problem: "Not signed in")]
        let accounts = WidgetSnapshot.accounts(known: known, sessions: sessions) { $0.uppercased() }
        let limits = WidgetSnapshot(macID: "a", mac: "Studio", agents: AgentsStatus(), accounts: accounts, at: now).limits(at: now)
        XCTAssertEqual(limits.map(\.agent), ["CLAUDE", "CLAUDE", "CODEX"])
        XCTAssertEqual(limits.map(\.title), ["5h", "Week", "5h"])
        XCTAssertEqual(limits.map(\.text), ["88% left", "62% left", "75% left"], "the session whose limits are the newest, and the service where it answered")
    }

    /// WIDGET-2: it is drawn again as each limit starts over, and given anew
    /// only when it says something else.
    func testWhenItChanges() throws {
        let snapshot = snapshot()
        XCTAssertEqual(snapshot.moments(from: now), [now, now.addingTimeInterval(600), now.addingTimeInterval(9000)])
        XCTAssertEqual(snapshot.moments(from: now.addingTimeInterval(700)).count, 2, "one that is past is not waited for")
        XCTAssertTrue(self.snapshot(at: now.addingTimeInterval(60)).says(theSameAs: snapshot))
        var other = snapshot
        other.agents.permission = 1
        XCTAssertFalse(other.says(theSameAs: snapshot))
        XCTAssertFalse(snapshot.says(theSameAs: nil))
        XCTAssertEqual(try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
    }

    /// WIDGET-5: the sessions that work are named, after those that wait and
    /// before those that are done, each kind keeping a row where not all fit.
    func testTheSessionsItNames() throws {
        let agents = AgentsStatus(working: 3, permission: 2, done: 2, waiting: ["w1", "w2"], doneNames: ["d1", "d2"])
        let snapshot = WidgetSnapshot(macID: "a", mac: "Studio", agents: agents, accounts: [], workingNames: ["r1", "r2", "r3"], at: now)
        XCTAssertEqual(snapshot.names(most: 5).map(\.name), ["w1", "w2", "r1", "r2", "d1"])
        XCTAssertEqual(snapshot.names(most: 3), [.init(.waiting, "w1"), .init(.working, "r1"), .init(.done, "d1")])
        XCTAssertEqual(snapshot.names(most: 1).map(\.name), ["w1"])
        XCTAssertEqual(snapshot.names(most: 0), [])
        XCTAssertEqual(snapshot.names(most: 9).count, 7)
        var renamed = snapshot
        renamed.workingNames = ["another"]
        XCTAssertFalse(renamed.says(theSameAs: snapshot), "a new title is not drawn")

        func session(_ id: UInt32, _ title: String, _ state: AgentState?) -> SessionInfo {
            SessionInfo(id: id, title: title, cwd: "/", size: .default, createdAt: now, agent: "claude", state: state)
        }
        XCTAssertEqual(WidgetSnapshot.workingNames(of: [session(1, "one", .working(since: now)), session(2, "two", .done(said: nil)), session(3, "three", nil)]), ["one"])
    }

    /// One kept by an earlier release has no such names, and is still read.
    func testASnapshotOfAnEarlierReleaseIsRead() throws {
        var kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot())) as? [String: Any])
        kept["workingNames"] = nil
        let read = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: kept))
        XCTAssertEqual(read.names(most: 5), [])
    }
}
