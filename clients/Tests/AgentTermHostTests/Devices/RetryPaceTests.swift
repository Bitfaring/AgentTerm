import AgentTermClient
import XCTest

/// HOME-6: a computer that stays out of reach is tried less and less often,
/// one whose session is on screen every few seconds.
final class RetryPaceTests: XCTestCase {
    func testAComputerThatIsOffIsTriedLessAndLessOften() {
        XCTAssertEqual((0...6).map { RetryPace.delay(after: $0, isWatched: false) }, [0.5, 3, 6, 12, 24, 30, 30])
        XCTAssertEqual(RetryPace.delay(after: 10_000, isWatched: false), 30)
    }

    func testOneWhoseSessionIsOnScreenIsTriedEveryFewSeconds() {
        XCTAssertEqual((0...4).map { RetryPace.delay(after: $0, isWatched: true) }, [0.5, 3, 3, 3, 3])
    }
}
