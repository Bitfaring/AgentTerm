import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Settings > Speech: the language dictation listens for, and whether an
/// agent's answers are read aloud by themselves.
struct SpeechSettingsView: View {
    @AppStorage(Dictation.chosenKey) private var chosen = ""
    @AppStorage(AnswerReader.automaticKey) private var isAutomatic = false
    @State private var languages: [String] = []

    /// The Mac's own, as it would be picked now.
    private var own: String? { DictationLanguage.pick(chosen: nil, preferred: Locale.preferredLanguages, supported: languages) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHeader(symbol: "waveform", tint: .indigo, title: SpokenWords.settings, subtitle: "Talk to the terminal, and hear what the agent answers.")
            if Dictation.isThere {
                SettingsCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DictationWords.language).font(.system(size: 13, weight: .medium))
                            Text(DictationWords.detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Picker(DictationWords.language, selection: $chosen) {
                            Text(DictationWords.automatic(own.map(Dictation.name))).tag("")
                            Divider()
                            ForEach(languages, id: \.self) { Text(Dictation.name($0)).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel(DictationWords.language)
                        .accessibilityIdentifier("dictation-language")
                    }
                }
            }
            SettingsCard {
                SettingSwitch(
                    SpokenWords.automatic, id: "read-aloud", detail: SpokenWords.automaticDetail,
                    help: "The speaker button over the terminal reads the last answer at any time, and stops it.", isOn: $isAutomatic)
            }
        }
        .padding(24)
        .frame(maxWidth: 680, alignment: .top)
        .frame(maxWidth: .infinity)
        .task { languages = await Dictation.languages() }
    }
}
