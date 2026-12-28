import XCTest

@testable import AgentTermProtocol

/// IOS-30: what is said goes after what was written, and changes until it is settled.
final class DictationTests: XCTestCase {
    func testWhatIsHeardChangesUntilItIsSettled() {
        var said = DictatedText(after: "")
        said.hear("fix the log", isFinal: false)
        XCTAssertEqual(said.text, "fix the log")
        said.hear("Fix the login test", isFinal: false)
        XCTAssertEqual(said.text, "Fix the login test")
        said.hear("Fix the login test.", isFinal: true)
        said.hear("then", isFinal: false)
        XCTAssertEqual(said.text, "Fix the login test. then")
        said.hear("Then run it.", isFinal: true)
        XCTAssertEqual(said.text, "Fix the login test. Then run it.")
    }

    func testItGoesAfterWhatWasWritten() {
        var said = DictatedText(after: "Sửa")
        XCTAssertEqual(said.text, "Sửa")
        said.hear("lỗi đăng nhập", isFinal: false)
        XCTAssertEqual(said.text, "Sửa lỗi đăng nhập")
        var line = DictatedText(after: "First line\n")
        line.hear("second", isFinal: true)
        XCTAssertEqual(line.text, "First line\nsecond")
        // Nothing heard after all: what was written is as it was.
        line = DictatedText(after: "as it was ")
        line.hear("", isFinal: true)
        XCTAssertEqual(line.text, "as it was ")
    }

    func testNoSpaceWhereTheScriptHasNone() {
        var said = DictatedText(after: "ログイン")
        said.hear("を直して", isFinal: true)
        XCTAssertEqual(said.text, "ログインを直して")
        var stop = DictatedText(after: "done")
        stop.hear(", then go on", isFinal: true)
        XCTAssertEqual(stop.text, "done, then go on")
    }

    /// SPEECH-2: a new line would be Return, and would send it.
    func testNothingHeardIsReturnInATerminal() {
        XCTAssertEqual(DictatedText.forTerminal("Run the tests.\nThen\r\n tell me\t now\u{3}"), "Run the tests. Then tell me now ")
        XCTAssertEqual(DictatedText.forTerminal("ログインを直して"), "ログインを直して")
        XCTAssertEqual(DictatedText.forTerminal(" \n "), "")
    }

    func testTheLanguageIsTheDevicesUntilAnotherIsPicked() {
        let supported = ["de-DE", "en-AU", "en-US", "vi-VN"]
        XCTAssertEqual(DictationLanguage.pick(chosen: nil, preferred: ["vi-VN", "en-US"], supported: supported), "vi-VN")
        XCTAssertEqual(DictationLanguage.pick(chosen: "en-US", preferred: ["vi-VN"], supported: supported), "en-US")
        XCTAssertEqual(DictationLanguage.pick(chosen: nil, preferred: ["en-VN"], supported: supported), "en-US")
        XCTAssertEqual(DictationLanguage.pick(chosen: nil, preferred: ["vi"], supported: supported), "vi-VN")
        // One picked that the device no longer knows; a language it does not know at all.
        XCTAssertEqual(DictationLanguage.pick(chosen: "xx-XX", preferred: ["de-AT"], supported: supported), "de-DE")
        XCTAssertEqual(DictationLanguage.pick(chosen: nil, preferred: ["is-IS"], supported: supported), "en-US")
        XCTAssertNil(DictationLanguage.pick(chosen: nil, preferred: ["vi-VN"], supported: []))
    }
}
