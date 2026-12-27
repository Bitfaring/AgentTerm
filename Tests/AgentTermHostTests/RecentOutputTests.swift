import XCTest

@testable import AgentTermHost

final class RecentOutputTests: XCTestCase {
    /// Whatever the sizes of the pieces, its end is the end of what was written.
    func testItsEndIsTheEndOfWhatWasWritten() {
        var recent = RecentOutput(limit: 50_000), all = Data()
        var seed: UInt64 = 7
        for index in 0..<400 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let size = index % 9 == 0 ? Int(seed >> 33) % 40_000 : Int(seed >> 33) % 300
            let piece = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &+ index) })
            recent.append(piece)
            all += piece
            XCTAssertGreaterThanOrEqual(recent.count, min(all.count, 50_000))
            XCTAssertLessThan(recent.count, 50_000 + 40_000)
            for length in [0, 1, 777, recent.count] { XCTAssertEqual(recent.suffix(length), all.suffix(length)) }
        }
        XCTAssertEqual(recent.suffix(.max).count, recent.count)
    }
}
