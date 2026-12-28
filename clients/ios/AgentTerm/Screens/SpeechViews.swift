import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// The microphone beside the message field: a tap starts and stops.
struct DictationButton: View {
    @ObservedObject var dictation: Dictation
    let isSmall: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Group {
                if case .gettingReady = dictation.phase {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: dictation.phase == .listening ? "stop.circle.fill" : "mic")
                        .font(.system(size: dictation.phase == .listening ? (isSmall ? 26 : 30) : 20))
                        .foregroundStyle(dictation.phase == .listening ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
            }
            .frame(width: 36, height: isSmall ? 32 : 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dictation.phase == .idle ? DictationWords.start : DictationWords.stop)
        .accessibilityIdentifier("compose-dictate")
    }
}

/// Reads the agent's last answer aloud, or stops that.
struct ReadAnswerButton: View {
    @ObservedObject var reader: AnswerReader
    let answer: String?

    var body: some View {
        Button {
            if reader.isReading { reader.stop() } else if let answer { reader.read(answer) }
        } label: {
            Label(reader.isReading ? SpokenWords.stop : SpokenWords.start, systemImage: reader.isReading ? "stop.circle.fill" : "speaker.wave.2")
        }
        .disabled(!reader.isReading && answer == nil)
        .accessibilityIdentifier("read-answer")
    }
}

/// Settings > Speech: the language listened for, and whether answers are
/// read aloud by themselves.
struct SpeechSection: View {
    @AppStorage(Dictation.chosenKey) private var chosen = ""
    @AppStorage(AnswerReader.automaticKey) private var isAutomatic = false
    @State private var languages: [String] = []

    /// The device's own, as it would be picked now.
    private var own: String? { DictationLanguage.pick(chosen: nil, preferred: Locale.preferredLanguages, supported: languages) }

    var body: some View {
        Section {
            Toggle(SpokenWords.automatic, isOn: $isAutomatic)
                .accessibilityIdentifier("read-aloud")
            if Dictation.isThere {
                Picker(DictationWords.language, selection: $chosen) {
                    Text(DictationWords.automatic(own.map(Dictation.name))).tag("")
                    ForEach(languages, id: \.self) { Text(Dictation.name($0)).tag($0) }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("dictation-language")
            }
        } header: {
            Text(SpokenWords.settings)
        } footer: {
            Text(SpokenWords.automaticDetail + (Dictation.isThere ? "\n\n" + DictationWords.detail : ""))
        }
        .task { languages = await Dictation.languages() }
    }
}
