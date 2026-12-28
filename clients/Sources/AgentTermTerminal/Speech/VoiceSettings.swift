import AVFoundation
import AgentTermProtocol
import Combine

/// A voice of this device, as Settings lists it.
public struct SpokenVoice: Identifiable, Hashable, Sendable {
    public let id: String
    /// Its name, with how good it is when better than usual.
    public let title: String
    public let quality: Int
}

/// How answers are read aloud on this device: which voice for each
/// language, and how fast. Each device keeps its own, as the voices
/// downloaded on it are.
@MainActor
public final class VoiceSettings: ObservableObject {
    /// The languages there is a voice for, the device's own first.
    @Published public private(set) var languages: [String] = []
    @Published public var language = ""
    @Published private var chosen = VoiceSettings.chosenVoices
    @Published public var rate = VoiceSettings.speakingRate {
        didSet { UserDefaults.standard.set(rate, forKey: Self.rateKey) }
    }
    private var voicesByLanguage: [String: [SpokenVoice]] = [:]

    public init() {}

    // MARK: What is kept

    private static let voicesKey = "spokenVoices"
    private static let rateKey = "speakingRate"
    private static let usualRate = Double(AVSpeechUtteranceDefaultSpeechRate)
    /// The system's usual rate in the middle; past these a voice is hard to follow.
    public static let rates = (usualRate - 0.2)...(usualRate + 0.2)
    public static let rateStep = 0.05

    /// The voices picked, by their language's code.
    private static var chosenVoices: [String: String] { UserDefaults.standard.dictionary(forKey: voicesKey) as? [String: String] ?? [:] }
    static var speakingRate: Double {
        guard let kept = UserDefaults.standard.object(forKey: rateKey) as? Double else { return usualRate }
        return min(max(kept, rates.lowerBound), rates.upperBound)
    }

    /// The voice picked for a language, while the device still has it.
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        chosenVoices[code(language)].flatMap(AVSpeechSynthesisVoice.init(identifier:))
    }

    static func code(_ language: String) -> String { language.split(separator: "-").first.map(String.init) ?? language }

    // MARK: What is shown

    /// Asked of the system away from the main thread, which it can hold up.
    public func load() async {
        let found = await Task.detached { Self.installed() }.value
        voicesByLanguage = found
        var own: [String] = []
        for code in Locale.preferredLanguages.map(Self.code) where found[code] != nil && !own.contains(code) { own.append(code) }
        languages = own + found.keys.filter { !own.contains($0) }.sorted { Self.name(of: $0).localizedCompare(Self.name(of: $1)) == .orderedAscending }
        if found[language] == nil { language = languages.first ?? "" }
    }

    nonisolated private static func installed() -> [String: [SpokenVoice]] {
        var found: [String: [SpokenVoice]] = [:]
        for voice in AVSpeechSynthesisVoice.speechVoices() where !voice.voiceTraits.contains(.isNoveltyVoice) {
            let region = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
            let quality = SpokenWords.quality(isEnhanced: voice.quality == .enhanced, isPremium: voice.quality == .premium)
            // Some names say it already: "Ava (Premium)".
            let title = quality.map { voice.name.contains($0) ? voice.name : "\(voice.name) (\($0))" } ?? voice.name
            let code = voice.language.split(separator: "-").first.map(String.init) ?? voice.language
            found[code, default: []].append(SpokenVoice(id: voice.identifier, title: "\(title), \(region)", quality: voice.quality.rawValue))
        }
        return found.mapValues { $0.sorted { ($1.quality, $0.title) < ($0.quality, $1.title) } }
    }

    public static func name(of language: String) -> String { Locale.current.localizedString(forIdentifier: language) ?? language }

    public var voices: [SpokenVoice] { voicesByLanguage[language] ?? [] }

    /// The voice picked for the language shown; empty while the app picks.
    public var voice: String {
        get { chosen[language].flatMap { id in voices.contains { $0.id == id } ? id : nil } ?? "" }
        set {
            chosen[language] = newValue.isEmpty ? nil : newValue
            UserDefaults.standard.set(chosen, forKey: Self.voicesKey)
        }
    }

    /// Lets the voice of the language shown be heard, as it is set now: with
    /// an answer in it, or for a language there is none in, its own name.
    public func sample(with reader: AnswerReader) {
        guard !language.isEmpty else { return }
        let words = SpokenWords.sampleAnswers[language] ?? Locale(identifier: language).localizedString(forIdentifier: language) ?? language
        reader.sample(words, in: language)
    }
}
