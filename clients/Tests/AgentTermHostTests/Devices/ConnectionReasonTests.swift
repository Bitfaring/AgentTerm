import Network
import XCTest

@testable import AgentTermClient

final class ConnectionReasonTests: XCTestCase {
    /// HOME-4: why a computer is out of reach is a sentence, without the
    /// system's own error and its number.
    func testWhyAComputerIsNotReachedIsSaidInWords() {
        XCTAssertEqual(ConnectionReason.words(for: .posix(.ECONNREFUSED)), "The computer is there, but AgentTerm does not answer on it.")
        for code: POSIXErrorCode in [.ETIMEDOUT, .EHOSTUNREACH, .ENETUNREACH, .ENETDOWN, .ECONNRESET, .ECONNABORTED, .EPIPE] {
            let words = ConnectionReason.words(for: .posix(code))
            XCTAssertFalse(words.contains("NWError"), words)
            XCTAssertEqual(words.last, ".")
        }
        // Anything else as the system says it, still a sentence.
        XCTAssertTrue(ConnectionReason.words(for: .posix(.EINVAL)).hasSuffix("."))
    }
}
