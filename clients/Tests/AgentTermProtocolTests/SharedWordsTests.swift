import AgentTermProtocol
import XCTest

/// The words both apps show, written once (principle 9): a Mac that is not
/// connected (#280, #281, #286), and the questions before what cannot be
/// undone (#308).
final class SharedWordsTests: XCTestCase {
    func testWhatIsSaidWhenTheMacIsNotConnected() {
        XCTAssertTrue(ComposeWords.notConnected("Studio").contains("Your message is kept"))
        XCTAssertTrue(ComposeWords.keysNotSent("Studio").contains("dropped, not sent later"))
    }

    func testTheQuestionsBeforeDeleting() {
        XCTAssertEqual(DeleteWords.deviceTitle("iPhone"), "Remove “iPhone”?")
    }
}
