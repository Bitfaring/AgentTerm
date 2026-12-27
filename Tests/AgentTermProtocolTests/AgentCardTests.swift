import XCTest

@testable import AgentTermProtocol

final class AgentCardTests: XCTestCase {
    private func session(_ id: SessionID, _ name: String, _ state: AgentState?, agent: String? = "claude", unseen: Bool? = nil) -> SessionInfo {
        var info = SessionInfo(id: id, title: name, cwd: "/Users/x/my-app", size: .default, createdAt: Date(timeIntervalSince1970: 0), agent: agent, state: state)
        info.unseen = unseen
        return info
    }

    private let permission = AgentState.waitingForPermission(PermissionChoice.question(command: "swift test"))

    /// SIRI-1: those that wait come first, a shell is none of them.
    func testTheOrderIsByWhatNeedsTheUser() {
        let cards = AgentCard.cards(of: [
            session(1, "seen", .done(said: nil)), session(2, "works", .working(since: Date())), session(3, "zsh", nil, agent: nil),
            session(4, "new", .done(said: "It is in."), unseen: true), session(5, "asks", .waitingForAnswer(AgentQuestion(text: "Which?", choices: ["A", "B"]))),
            session(6, "wants", permission),
        ])
        XCTAssertEqual(cards.map(\.name), ["asks", "wants", "new", "works", "seen"])
        XCTAssertEqual(cards.map(\.kind), [.asking, .permission, .done, .working, .done])
        XCTAssertEqual(cards[1].choices, ["Allow", "Deny"])
        XCTAssertEqual(cards[1].words, "swift test")
        XCTAssertEqual(cards[0].folder, "my-app")
        XCTAssertEqual(cards[1].digest, PushNotice.digest(permission))
        XCTAssertEqual(try JSONDecoder().decode([AgentCard].self, from: JSONEncoder().encode(cards)), cards)
    }

    /// SIRI-2: a permission is given with its own word alone; a sentence, or
    /// anything to an agent at work, is not sent.
    func testWhatEachTakes() throws {
        let cards = AgentCard.cards(of: [
            session(1, "wants", permission), session(2, "asks", .waitingForAnswer(AgentQuestion(text: "Which?", choices: ["The CSV parser"]))),
            session(3, "works", .working(since: Date())), session(4, "done", .done(said: nil)),
            session(5, "long", .waitingForPermission(PermissionChoice.question(command: String(repeating: "x", count: 400)))),
        ])
        func answer(_ name: String, _ text: String) throws -> Result<String, AgentErrand.Failure> { try XCTUnwrap(cards.first { $0.name == name }).answer(text) }
        XCTAssertEqual(try answer("wants", " allow "), .success("Allow"))
        XCTAssertEqual(try answer("wants", "allow it, but run the linter first"), .failure(.needsAChoice(["Allow", "Deny"])))
        XCTAssertEqual(try answer("long", "Allow"), .failure(.needsAChoice([])))
        XCTAssertEqual(try answer("asks", "the csv parser"), .success("The CSV parser"))
        XCTAssertEqual(try answer("asks", "Both of them"), .success("Both of them"))
        XCTAssertEqual(try answer("works", "stop"), .failure(.busy("works")))
        XCTAssertEqual(try answer("done", "add tests\n"), .success("add tests"))
        XCTAssertEqual(try answer("done", "  "), .failure(.nothingToSend))
    }

    /// SIRI-1: what Siri says of them.
    func testWhatIsSaid() {
        func words(_ sessions: [SessionInfo]) -> String { AgentWords.waiting(AgentCard.cards(of: sessions), mac: "Studio") }
        XCTAssertEqual(words([]), "No agent is waiting on Studio.")
        XCTAssertEqual(words([session(1, "a", .working(since: Date()))]), "No agent is waiting on Studio. 1 is working.")
        XCTAssertEqual(words([session(1, "Parser", permission)]), "Parser needs permission.")
        XCTAssertEqual(words((1...5).map { session($0, "S\($0)", permission) }), "S1 needs permission, S2 needs permission, S3 needs permission, and 2 more wait.")
    }

    /// WATCH-1: what goes between the watch and the iPhone, and no more of
    /// it than one message holds.
    func testTheMessagesOfTheWatch() throws {
        let many = (1...200).map { session($0, String(repeating: "n", count: 80), .done(said: String(repeating: "w", count: 5000))) }
        let reply = WatchReply.agents(WatchAgents(mac: "Studio", cards: AgentCard.cards(of: many), at: Date(timeIntervalSince1970: 1)))
        let data = try JSONEncoder().encode(reply)
        XCTAssertLessThan(data.count, 60_000, "larger than WatchConnectivity takes")
        XCTAssertEqual(try JSONDecoder().decode(WatchReply.self, from: data), reply)
        let request = WatchRequest.answer(session: 4, digest: "d", text: "Allow")
        XCTAssertEqual(try JSONDecoder().decode(WatchRequest.self, from: JSONEncoder().encode(request)), request)
    }
}
