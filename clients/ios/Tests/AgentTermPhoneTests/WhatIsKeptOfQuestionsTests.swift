import AgentTermProtocol
import UserNotifications
import XCTest

/// PERF-25 (#376): what the phone keeps for a question of an agent goes with
/// the question.
final class WhatIsKeptOfQuestionsTests: XCTestCase {
    private let asking = AgentState.waitingForAnswer(AgentQuestion(text: "Which colour?", choices: ["red", "blue"]))

    func testTheButtonsGoWithTheirNotification() {
        var choices = ChoiceCategories()
        let notice = AgentNotice(session: 1, name: "review", folder: "app", state: asking)
        let first = choices.category(of: notice, request: "mac/1"), second = choices.category(of: notice, request: "mac/2")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(Set(choices.all.map(\.identifier)), [first, second])
        choices.forget(["mac/1", "never told of"])
        XCTAssertEqual(choices.all.map(\.identifier), [second])
        choices.forget(["mac/2"])
        XCTAssertEqual(choices.all, [])
    }

    func testAnswersGoWithTheirSession() throws {
        let drafts = Drafts()
        let running = SessionInfo(id: 1, title: "one", cwd: "/p", size: .default, createdAt: Date(timeIntervalSince1970: 1))
        let ended = SessionInfo(id: 2, title: "two", cwd: "/p", size: .default, createdAt: Date(timeIntervalSince1970: 2))
        let keys = [Drafts.key(mac: "here", session: running), Drafts.key(mac: "here", session: ended), Drafts.key(mac: "gone", session: running)]
        for key in keys { drafts.setAnswer("red", for: key, to: asking) }
        drafts.prune(mac: "here", keeping: [running], paired: ["here"])
        XCTAssertEqual(keys.map { drafts.answer($0, to: asking) }, ["red", "", ""])
    }
}
