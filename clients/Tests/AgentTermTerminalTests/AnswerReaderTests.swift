import AgentTermProtocol
import XCTest

@testable import AgentTermTerminal

/// SPEECH-3: an answer is read in its own language, by a voice the device has.
@MainActor
final class AnswerReaderTests: XCTestCase {
    func testTheLanguageIsTheAnswers() {
        XCTAssertEqual(AnswerReader.language(of: "Mình đã sửa lỗi đăng nhập và chạy lại toàn bộ các bài kiểm tra."), "vi")
        XCTAssertEqual(AnswerReader.language(of: "I fixed the login test and ran all of the tests again."), "en")
    }

    func testTheVoiceSpeaksTheLanguage() throws {
        let voice = try XCTUnwrap(AnswerReader.voice(for: "en"), "a Mac always has an English voice")
        XCTAssertTrue(voice.language.hasPrefix("en"), voice.language)
        XCTAssertFalse(voice.voiceTraits.contains(.isNoveltyVoice), voice.name)
        XCTAssertNil(AnswerReader.voice(for: "tlh"))
    }

    func testAnAnswerThatIsAllCodeIsSaidToBe() {
        let reader = AnswerReader()
        var problems: [String] = []
        let watch = reader.problems.sink { problems.append($0) }
        reader.read("```\ncode\n```")
        XCTAssertFalse(reader.isReading)
        reader.read("```\ncode\n```", asked: false)
        XCTAssertEqual(problems, [SpokenWords.onlyCode])
        watch.cancel()
    }
}
