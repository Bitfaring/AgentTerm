import AgentTermProtocol
import XCTest

@testable import AgentTermTerminal

/// What the emulator answers to a replay must not reach the program.
@MainActor
final class ReplayTests: XCTestCase {
    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testAReplayThatTakesLongerThanTheTimeoutIsStillAReplay() {
        let controller = TerminalController(session: 1)
        var sent = Data()
        controller.onInput = { sent.append($0) }
        controller.replayQuiet = 1.5
        controller.beginReplay(size: TermSize(cols: 80, rows: 24))
        // The replay comes in pieces over a slow link: longer in all than
        // the timeout, but never quiet for that long.
        for piece in 0..<6 {
            controller.feed(Data("piece \(piece)\r\n".utf8))
            spin(0.4)
        }
        // A question the program asked long ago: where is the cursor.
        controller.feed(Data("\u{1b}[6n".utf8))
        spin(0.1)
        XCTAssertEqual(String(decoding: sent, as: UTF8.self), "", "an answer to the replay was sent on as input")

        controller.endReplay()
        spin(0.2)
        XCTAssertEqual(String(decoding: sent, as: UTF8.self), "", "the answer to the mark was sent on as input")
        // After the replay the program gets its answers again.
        controller.feed(Data("\u{1b}[6n".utf8))
        spin(0.1)
        XCTAssertTrue(String(decoding: sent, as: UTF8.self).hasSuffix("R"), "a live question got no answer")
    }

    func testAReplayThatStopsWithoutItsEndDoesNotSilenceTheTerminalForGood() {
        let controller = TerminalController(session: 1)
        var sent = Data()
        controller.onInput = { sent.append($0) }
        controller.replayQuiet = 0.2
        controller.beginReplay()
        controller.feed(Data("some output\r\n".utf8))
        spin(1)
        controller.feed(Data("\u{1b}[6n".utf8))
        spin(0.1)
        XCTAssertTrue(String(decoding: sent, as: UTF8.self).hasSuffix("R"))
    }

    #if os(macOS)
    /// SIZE-18: a session left at a taller size than its pane, a phone's, is
    /// shown again. The view is laid out while the replay is on its way: were
    /// it to take the pane's rows then, the replay's own would push its first
    /// ones, the prompt with them, out of the screen.
    func testAReplayIsDrawnAtTheSizeItWasMadeFor() {
        for hostAnswersMeanwhile in [false, true] {
            let controller = TerminalController(session: 1)
            controller.beginReplay(size: TermSize(cols: 80, rows: 24))
            let pane = controller.view.size(of: TermSize(cols: 100, rows: 10))
            controller.view.setFrameSize(NSSize(width: pane.width + 1, height: pane.height + 1))
            if hostAnswersMeanwhile { controller.hostResized(to: TermSize(cols: 80, rows: 24), driver: true) }
            controller.feed(Data(("\u{1b}[H\u{1b}[2J\u{1b}[3Jprompt % " + String(repeating: "\r\n", count: 23) + "\u{1b}[1;10H").utf8))
            XCTAssertEqual(controller.linesAbove, 0, "the prompt was pushed out of the screen")
            controller.endReplay()
            spin(0.2)
            // Then the pane's own size.
            XCTAssertEqual(controller.view.gridSize, pane)
        }
    }
    #endif

    /// SIZE-19: what fits is not known before the terminal is laid out, only
    /// made up as 80x24. A session another device has at that very size is
    /// that device's all the same.
    func testAnotherDevicesSizeIsForeignBeforeAnythingIsLaidOut() {
        let controller = TerminalController(session: 1)
        controller.hostResized(to: .default, driver: false)
        XCTAssertEqual(controller.foreignSize, .default)
        controller.hostResized(to: .default, driver: true)
        XCTAssertNil(controller.foreignSize)
    }
}
