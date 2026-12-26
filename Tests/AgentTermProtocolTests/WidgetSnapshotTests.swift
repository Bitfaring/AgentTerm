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
}
