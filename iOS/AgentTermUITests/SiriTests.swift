import AppIntentsTesting
import XCTest

/// The app's intents run as Siri and Shortcuts run them, by the system in
/// the app's own process, with the app not running before.
enum SiriTests {
    /// SIRI-3: which agents wait is said, and an answer reaches the agent,
    /// with no screen of the app; then the agent is opened.
    @available(iOS 27.0, *)
    static func answerTheAgentThatAsks(_ app: XCUIApplication) async throws {
        let intents = IntentDefinitions(bundleIdentifier: "com.manhpham.agentterm.dev").intents
        let which = intents["WaitingAgentsIntent"].makeIntent()

        let asking: [AnyAppEntity] = try await which.run().value
        XCTAssertEqual(asking.count, 1, "the agent that asks is not the one said to wait")
        let agent = try XCTUnwrap(asking.first)
        let isWaiting: Bool = try agent.isWaiting
        XCTAssertTrue(isWaiting)
        let status: String = try agent.status
        XCTAssertEqual(status, "asks a question")

        try await intents["SendToAgentIntent"].makeIntent(agent: agent, message: "the json parser").run()
        // The stand-in takes a moment to say its turn is over.
        try await Task.sleep(for: .seconds(3))
        let after: [AnyAppEntity] = try await which.run().value
        XCTAssertEqual(after.count, 0, "the agent still waits after it was answered")

        // Done: it takes its next instruction.
        try await intents["SendToAgentIntent"].makeIntent(agent: agent, message: "add tests for it").run()

        try await intents["OpenAgentIntent"].makeIntent(target: agent).run()
        let opened = await app.wait(for: .runningForeground, timeout: 10)
        XCTAssertTrue(opened, "the app did not come to the front")
        let compose = await app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 10)
        XCTAssertTrue(compose, "the agent's session did not open")
    }
}
