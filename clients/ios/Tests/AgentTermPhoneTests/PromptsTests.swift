import XCTest

/// IOS-33 and IOS-34: the prompts the user saved, and the ones sent last.
@MainActor
final class PromptsTests: XCTestCase {
    override func setUp() async throws { clear() }
    override func tearDown() async throws { clear() }

    private func clear() { for file in ["savedPrompts", "recentPrompts"] { PrivateFiles.remove(file) } }

    func testSavedPromptsAreKeptInTheirOrder() {
        let prompts = Prompts()
        XCTAssertEqual(prompts.saved, [])
        let first = SavedPrompt(name: "", text: "\n  Run all the tests\nand fix what fails")
        let second = SavedPrompt(name: "Plan", text: "Plan first")
        let third = SavedPrompt(name: "Commit", text: "Write it")
        for prompt in [first, second, third] { prompts.save(prompt) }
        XCTAssertEqual(prompts.saved.map(\.title), ["Run all the tests", "Plan", "Commit"], "without a name it is called by its first line")
        XCTAssertEqual(prompts.saved.map(\.detail), ["and fix what fails", "Plan first", "Write it"])
        XCTAssertNil(SavedPrompt(name: "", text: "Plan first").detail, "the same words twice in a row")
        prompts.move(from: [2], to: 0)
        prompts.move(from: [1], to: 3)
        var changed = second
        changed.text = "Plan first, then wait"
        prompts.save(changed)
        prompts.save(SavedPrompt(name: "Nothing", text: " \n "))
        XCTAssertEqual(Prompts().saved, [third, changed, first], "another order after the app was closed")
        prompts.delete(third.id)
        XCTAssertEqual(Prompts().saved, [changed, first])
    }

    func testRecentPromptsAreTheNewestOnce() {
        let prompts = Prompts()
        for text in ["one", "two", " one\n", "", "  ", String(repeating: "x", count: Prompts.longestRecent + 1)] { prompts.sent(text) }
        XCTAssertEqual(prompts.recent, ["one", "two"])
        for number in 0..<Prompts.mostRecent { prompts.sent("prompt \(number)") }
        XCTAssertEqual(prompts.recent.count, Prompts.mostRecent)
        XCTAssertEqual(prompts.recent.first, "prompt \(Prompts.mostRecent - 1)")
        prompts.forget("prompt 3")
        XCTAssertFalse(Prompts().recent.contains("prompt 3"), "deleted, it came back with the app")
        prompts.forgetAll()
        XCTAssertEqual(Prompts().recent, [])
    }

    func testAPromptGoesAfterWhatIsWritten() {
        XCTAssertEqual(Prompts.field("", adding: "Run the tests"), "Run the tests")
        XCTAssertEqual(Prompts.field("  ", adding: "Run the tests"), "Run the tests")
        XCTAssertEqual(Prompts.field("First this.", adding: "Run the tests"), "First this. Run the tests")
        XCTAssertEqual(Prompts.field("First this. ", adding: "Run the tests"), "First this. Run the tests")
        XCTAssertEqual(Prompts.field("First this.", adding: "one\ntwo"), "First this.\none\ntwo")
    }
}
