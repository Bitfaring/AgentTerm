import AVFoundation
import AgentTermProtocol
import Combine
import NaturalLanguage

/// Reads an agent's answer aloud, with the device's own voices and in the
/// language it is written in. Nothing is made before the first is read.
@MainActor
public final class AnswerReader: NSObject, ObservableObject {
    @Published public private(set) var isReading = false
    /// Why the last one was not read.
    public let problems = PassthroughSubject<String, Never>()

    /// Whether an answer is read by itself; off until the user wants it.
    public static let automaticKey = "readAnswersAloud"
    public static var isAutomatic: Bool { UserDefaults.standard.bool(forKey: automaticKey) }

    /// For tests, which run while someone works at the Mac.
    private static let isSilent = ProcessInfo.processInfo.environment["AGENTTERM_SILENT_SPEECH"] != nil

    private var synthesizer: AVSpeechSynthesizer?
    /// What is left to be said of the answer being read: an earlier one's
    /// end is told of after the next has begun.
    private var left: [AVSpeechUtterance] = []
    /// While the user dictates, nothing is read by itself into the microphone.
    public var isHeld = false

    override public init() { super.init() }

    /// The agent of the session on screen went from one state to another:
    /// what it just said is read when the user wants that, and what it said
    /// before is read no further.
    /// - Parameter isDriving: Whether the session is used from this device,
    ///   which is the one device that reads by itself.
    public func stateChanged(from before: AgentState?, to now: AgentState?, isDriving: Bool) {
        guard before != now else { return }
        guard now?.answer != nil else { return stop() }
        guard Self.isAutomatic, !isHeld, let answer = Self.answer(from: before, to: now, isDriving: isDriving) else { return }
        read(answer, asked: false)
    }

    /// The answer a change of state brought that is this device's to read:
    /// not one said before the app knew the session, nor one of a session
    /// used from another device, which reads it there.
    static func answer(from before: AgentState?, to now: AgentState?, isDriving: Bool) -> String? {
        before != nil && before != now && isDriving ? now?.answer : nil
    }

    /// - Parameter asked: Whether the user pressed for it, who is then told
    ///   that there is nothing to read.
    public func read(_ answer: String, asked: Bool = true) {
        stop()
        let paragraphs = SpokenAnswer.paragraphs(of: answer)
        guard !paragraphs.isEmpty else {
            if asked { problems.send(SpokenWords.onlyCode) }
            return
        }
        speak(paragraphs, in: Self.language(of: paragraphs.joined(separator: "\n")))
    }

    /// A few words in the voice set for a language, for Settings.
    public func sample(_ words: String, in language: String) {
        stop()
        speak([words], in: language)
    }

    private func speak(_ paragraphs: [String], in language: String) {
        guard let voice = Self.voice(for: language) else {
            problems.send(SpokenWords.noVoice(Locale.current.localizedString(forLanguageCode: language) ?? language))
            return
        }
        #if os(iOS)
        // Heard with the ringer off too: the user asked for it.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? session.setActive(true)
        #endif
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        self.synthesizer = synthesizer
        isReading = true
        let utterances = paragraphs.map { words in
            let utterance = AVSpeechUtterance(string: words)
            utterance.voice = voice
            utterance.rate = Float(VoiceSettings.speakingRate)
            utterance.postUtteranceDelay = 0.15
            if Self.isSilent { utterance.volume = 0 }
            return utterance
        }
        left = utterances
        utterances.forEach(synthesizer.speak)
    }

    /// At once, in the middle of a word.
    public func stop() {
        guard let synthesizer else { return }
        self.synthesizer = nil
        left = []
        synthesizer.stopSpeaking(at: .immediate)
        isReading = false
        #if os(iOS)
        // What played before plays on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func said(_ utterance: ObjectIdentifier) {
        guard let index = left.firstIndex(where: { ObjectIdentifier($0) == utterance }) else { return }
        left.remove(at: index)
        if left.isEmpty { stop() }
    }

    /// The language most of it is in; the device's own when that is not clear.
    static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let found = recognizer.dominantLanguage, found != .undetermined { return found.rawValue }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    /// The voice picked in Settings > Read Aloud; without one, the best there
    /// is for the language, in the user's own region where there is one; one
    /// the user picked in the system's settings before another as good.
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let chosen = VoiceSettings.voice(for: language) { return chosen }
        let code = language.split(separator: "-")[0]
        let own = Locale.preferredLanguages.first { $0.split(separator: "-")[0] == code } ?? language
        let picked = AVSpeechSynthesisVoice(language: own) ?? AVSpeechSynthesisVoice(language: language)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.split(separator: "-")[0] == code && !$0.voiceTraits.contains(.isNoveltyVoice) }
        func worth(_ voice: AVSpeechSynthesisVoice) -> Int {
            voice.quality.rawValue * 4 + (voice.language == picked?.language ? 2 : 0) + (voice.identifier == picked?.identifier ? 1 : 0)
        }
        return voices.max { worth($0) < worth($1) } ?? picked
    }
}

extension AnswerReader: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let utterance = ObjectIdentifier(utterance)
        Task { @MainActor in said(utterance) }
    }
}
