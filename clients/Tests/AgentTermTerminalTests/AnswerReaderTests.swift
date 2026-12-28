import AVFoundation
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

    /// SPEECH-10: a voice picked is taken for its language alone, and only
    /// while the device has it.
    func testTheVoicePickedReads() async throws {
        keepSettings()
        let settings = VoiceSettings()
        await settings.load()
        settings.language = "en"
        XCTAssertEqual(settings.voice, "", "a voice is picked though nobody did")
        let automatic = try XCTUnwrap(AnswerReader.voice(for: "en"))
        let other = try XCTUnwrap(settings.voices.first { $0.id != automatic.identifier }, "a Mac has more than one English voice")
        settings.voice = other.id
        XCTAssertEqual(AnswerReader.voice(for: "en")?.identifier, other.id)
        XCTAssertEqual(VoiceSettings().rate, Double(AVSpeechUtteranceDefaultSpeechRate))
        XCTAssertNotEqual(AnswerReader.voice(for: "vi")?.identifier, other.id)
        settings.voice = "a voice that was removed"
        XCTAssertEqual(AnswerReader.voice(for: "en")?.identifier, automatic.identifier)
        XCTAssertEqual(settings.voice, "", "a voice the device does not have shows as picked")
    }

    /// SPEECH-10: the rate is kept, within what the slider has.
    func testTheRateIsKept() {
        keepSettings()
        VoiceSettings().rate = 0.6
        XCTAssertEqual(VoiceSettings.speakingRate, 0.6)
        XCTAssertEqual(VoiceSettings().rate, 0.6)
        VoiceSettings().rate = 5
        XCTAssertEqual(VoiceSettings.speakingRate, VoiceSettings.rates.upperBound)
    }

    /// Nothing set before the test, and what was there put back after it.
    private func keepSettings() {
        let kept = UserDefaults.standard
        for key in ["spokenVoices", "speakingRate"] {
            let before = kept.object(forKey: key)
            kept.removeObject(forKey: key)
            addTeardownBlock { UserDefaults.standard.set(before, forKey: key) }
        }
    }

    /// SPEECH-11: an answer is read by itself on the device the session is
    /// used from, and on no other.
    func testOnlyTheDeviceInUseReadsByItself() {
        let working = AgentState.working(since: Date()), done = AgentState.done(said: "All pass.")
        XCTAssertEqual(AnswerReader.answer(from: working, to: done, isDriving: true), "All pass.")
        XCTAssertNil(AnswerReader.answer(from: working, to: done, isDriving: false), "a device that only looks on reads too")
        XCTAssertNil(AnswerReader.answer(from: nil, to: done, isDriving: true), "what was said before the app knew the session is read")
        XCTAssertNil(AnswerReader.answer(from: done, to: working, isDriving: true))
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
