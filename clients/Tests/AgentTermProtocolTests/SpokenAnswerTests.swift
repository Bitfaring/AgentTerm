import XCTest

@testable import AgentTermProtocol

/// SPEECH-1: what of an answer is read aloud.
final class SpokenAnswerTests: XCTestCase {
    func testTheMarksAreNotSaid() {
        let answer = """
            ## Done

            I **fixed** the *login* test in `snake_case_name.swift`, see [the guide](https://example.com/a/b).

            - [x] First
            * Second, 2 * 3 * 4
            1. Third
            > Quoted
            ---
            More at https://www.example.com/long/path?x=1
            """
        XCTAssertEqual(
            SpokenAnswer.paragraphs(of: answer),
            [
                "Done", "I fixed the login test in snake_case_name.swift, see the guide.", "First", "Second, 2 * 3 * 4", "1. Third", "Quoted",
                "More at example.com",
            ])
    }

    func testCodeIsLeftOut() {
        let answer = "Run this:\n\n```sh\nrm -rf build\n# not a heading\n```\n\nThen that.\n   ~~~~\n~~~\ncode\n~~~~\nĐã xong."
        XCTAssertEqual(SpokenAnswer.paragraphs(of: answer), ["Run this:", "Then that.", "Đã xong."])
        XCTAssertEqual(SpokenAnswer.paragraphs(of: "```\nonly code\n```"), [])
        // Cut off in the middle of a block.
        XCTAssertEqual(SpokenAnswer.paragraphs(of: "Before\n```\ncode"), ["Before"])
        XCTAssertEqual(SpokenAnswer.paragraphs(of: ""), [])
    }

    func testATableIsReadByItsCells() {
        XCTAssertEqual(SpokenAnswer.paragraphs(of: "| Test | Result |\n|---|:-:|\n| unit | passed |"), ["Test, Result", "unit, passed"])
    }

    func testOnlyOneThatIsDoneHasAnAnswer() {
        XCTAssertEqual(AgentState.done(said: "Yes.").answer, "Yes.")
        XCTAssertNil(AgentState.done(said: "").answer)
        XCTAssertNil(AgentState.done(said: nil).answer)
        XCTAssertNil(AgentState.working(since: Date()).answer)
    }
}
