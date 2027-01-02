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

    /// WIDGET-5: each session is listed once, by its name and what it does:
    /// those that wait, those that work, those that are done and not seen.
    func testTheSessionsItLists() {
        func session(_ id: UInt32, _ state: AgentState?, unseen: Bool? = nil) -> SessionInfo {
            var info = SessionInfo(id: id, title: "s\(id)", cwd: "/", size: .default, createdAt: now, agent: "claude", state: state)
            info.unseen = unseen
            return info
        }
        let sessions = [
            session(1, .done(said: nil), unseen: true), session(2, .working(since: now)), session(3, .done(said: nil)), session(4, nil),
            session(5, .waitingForAnswer(AgentQuestion(text: "Which?"))), session(6, .working(since: now)),
        ]
        let rows = WidgetSnapshot.rows(of: sessions)
        XCTAssertEqual(rows, [.init(5, "s5", .asking), .init(2, "s2", .working), .init(6, "s6", .working), .init(1, "s1", .done)])
        XCTAssertEqual(rows.map(\.doing), ["asks", "working", "working", "done"])
        let agents = AgentsStatus.of(sessions: sessions, failures: [])
        XCTAssertEqual(rows.count, agents.permission + agents.asking + agents.working + agents.done, "the list and the counts differ")
    }

    /// WIDGET-5: where not all fit, each kind keeps a row.
    func testTheRowsThatFit() {
        let rows: [WidgetSnapshot.Row] = [
            .init(1, "w1", .permission), .init(2, "w2", .asking), .init(3, "r1", .working), .init(4, "r2", .working), .init(5, "r3", .working), .init(6, "d1", .done),
            .init(7, "d2", .done),
        ]
        let snapshot = WidgetSnapshot(macID: "a", mac: "Studio", agents: AgentsStatus(), accounts: [], sessions: rows, at: now)
        XCTAssertEqual(snapshot.rows(most: 9), rows)
        XCTAssertEqual(snapshot.rows(most: 5).map(\.name), ["w1", "w2", "r1", "r2", "d1"])
        XCTAssertEqual(snapshot.rows(most: 3).map(\.name), ["w1", "r1", "d1"])
        XCTAssertEqual(snapshot.rows(most: 1).map(\.name), ["w1"])
        XCTAssertEqual(snapshot.rows(most: 0), [])
        var renamed = snapshot
        renamed.sessions?[2].name = "another"
        XCTAssertFalse(renamed.says(theSameAs: snapshot), "a new title is not drawn")
    }

    /// One kept by an earlier release has no such list, and is still read.
    func testASnapshotOfAnEarlierReleaseIsRead() throws {
        var kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot())) as? [String: Any])
        kept["sessions"] = nil
        kept["workingNames"] = ["one"]
        let read = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: kept))
        XCTAssertEqual(read.rows(most: 5), [])
        XCTAssertEqual(read.agents.summary, "1 working")
    }

    /// USAGE-15: what the iPhone's title says is left while the keyboard is up.
    func testWhatIsLeftWhereTheLeastIs() {
        func account(_ limits: [(String, Double)]) -> AccountUsage {
            AccountUsage(agent: "claude", groups: [AccountUsageGroup(limits: limits.map { AccountLimit(id: $0.0, title: $0.0, shortTitle: $0.0, usedPercent: $0.1) })])
        }
        let recorded = SessionUsage(limits: [UsageLimit(windowMinutes: 300, usedPercent: 12, resetsAt: nil), UsageLimit(windowMinutes: 10080, usedPercent: 38.4, resetsAt: nil)])
        XCTAssertEqual(AccountUsage.leastLeft(account([("5h", 91), ("Week", 40)]), recorded: recorded), "5h 9% left")
        XCTAssertEqual(AccountUsage.leastLeft(account([]), recorded: recorded), "Week 62% left")
        XCTAssertEqual(AccountUsage.leastLeft(account([("5h", 104)]), recorded: nil), "5h 0% left")
        XCTAssertNil(AccountUsage.leastLeft(nil, recorded: SessionUsage(model: "Haiku")))
    }
}
