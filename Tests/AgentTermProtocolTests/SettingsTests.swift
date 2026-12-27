import AgentTermProtocol
import XCTest

/// What 0.4.0 added to the protocol, and that what an older host sends still reads.
final class SettingsTests: XCTestCase {
    func testTheNewMessagesRoundTrip() {
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        let client: [ClientMessage] = [
            .setStartAtLogin(true),
            .attach(session: 3, size: TermSize(cols: 48, rows: 30), have: 123_456_789_012),
            .setKeepAwakeOptions(KeepAwakeOptions(display: true, onlyOnPower: true, minutes: 120, until: until)),
        ]
        // HIST-6: a phone asks for only so many lines above the screen.
        XCTAssertEqual(
            MessageCoding.decode(ClientMessage.self, from: MessageCoding.encode(ClientMessage.attach(session: 7, size: .default, history: 500))),
            .attach(session: 7, size: .default, history: 500))
        for message in client {
            XCTAssertEqual(MessageCoding.decode(ClientMessage.self, from: MessageCoding.encode(message)), message)
        }
        let server: [ServerMessage] = [
            .keepAwakeOptions(KeepAwakeOptions(display: true, minutes: 60, until: until)),
            .startAtLogin(true),
            .replaying(session: 3, from: 123_456_789_012),
            // HIST-6: how many lines above the screen the host keeps.
            .replaying(session: 3, from: 42, above: 19_500),
        ]
        for message in server {
            XCTAssertEqual(MessageCoding.decode(ServerMessage.self, from: MessageCoding.encode(message)), message)
        }
    }

    func testAnAttachWithoutAPlaceStillReads() throws {
        // As every client wrote it before a terminal could say where it is.
        let old = #"{"attach":{"session":7,"size":{"cols":120,"rows":40}}}"#
        XCTAssertEqual(MessageCoding.decode(ClientMessage.self, from: Data(old.utf8)), .attach(session: 7, size: TermSize(cols: 120, rows: 40)))
    }

    func testKeepAwakeLengthsAreNamed() {
        XCTAssertEqual(KeepAwakeOptions.label(minutes: nil), "Until turned off")
        XCTAssertEqual(KeepAwakeOptions.label(minutes: 60), "1 hour")
        XCTAssertEqual(KeepAwakeOptions.label(minutes: 240), "4 hours")
        XCTAssertEqual(KeepAwakeOptions.label(minutes: 45), "45 minutes")
        // Options an older app saved read with the rest left as it was.
        XCTAssertEqual(MessageCoding.decode(KeepAwakeOptions.self, from: Data(#"{"display":true,"onlyOnPower":false}"#.utf8)), KeepAwakeOptions(display: true))
    }
}
