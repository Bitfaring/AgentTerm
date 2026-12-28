import AgentTermTerminal
import XCTest

final class FramedGridTests: XCTestCase {
    private let pane = CGSize(width: 900, height: 700)

    /// SIZE-17: another device's screen as tall as the pane, as an iPhone's
    /// usually is, keeps its frame off every edge.
    func testTheFrameStaysOffTheEdges() {
        for grid in [CGSize(width: 380, height: 700), CGSize(width: 380, height: 690), CGSize(width: 380, height: 1800), CGSize(width: 2400, height: 1600)] {
            let framed = FramedGrid(grid: grid, in: pane)
            XCTAssertTrue(CGRect(origin: .zero, size: pane).insetBy(dx: 9, dy: 9).contains(framed.frame), "\(grid): \(framed.frame)")
            XCTAssertEqual(framed.rect.width / framed.rect.height, grid.width / grid.height, accuracy: 0.001, "\(grid) out of shape")
        }
    }

    /// SIZE-5: one with room to spare is in the middle, at its own size.
    func testASmallScreenIsInTheMiddleAtItsOwnSize() {
        let framed = FramedGrid(grid: CGSize(width: 300, height: 400), in: pane)
        XCTAssertEqual(framed.scale, 1)
        XCTAssertEqual(framed.rect, CGRect(x: 300, y: 150, width: 300, height: 400))
    }

    func testAPaneWithNoRoomIsNoCrash() {
        XCTAssertGreaterThan(FramedGrid(grid: CGSize(width: 300, height: 400), in: CGSize(width: 10, height: 10)).scale, 0)
        XCTAssertEqual(FramedGrid(grid: .zero, in: pane).scale, 1)
    }
}
