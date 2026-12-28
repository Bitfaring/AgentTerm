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

/// Settings > Dictation: the language listened for. Not listed before iOS
/// 26, as the microphone is not there.
struct DictationSettingsScreen: View {
    @AppStorage(Dictation.chosenKey) private var chosen = ""
    @State private var languages: [String] = []

    /// The device's own, as it would be picked now.
    private var own: String? { DictationLanguage.pick(chosen: nil, preferred: Locale.preferredLanguages, supported: languages) }

    var body: some View {
        Form {
            Section {
                Picker(DictationWords.language, selection: $chosen) {
                    Text(DictationWords.automatic(own.map(Dictation.name))).tag("")
                    ForEach(languages, id: \.self) { Text(Dictation.name($0)).tag($0) }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("dictation-language")
            } footer: {
                Text(DictationWords.detail)
            }
        }
        .navigationTitle(DictationWords.settings)
        .navigationBarTitleDisplayMode(.inline)
        .task { languages = await Dictation.languages() }
    }
}

/// Settings > Read Aloud: whether answers are read by themselves, how fast
/// and in which voice.
struct ReadAloudSettingsScreen: View {
    @AppStorage(AnswerReader.automaticKey) private var isAutomatic = false
    @StateObject private var voices = VoiceSettings()

    var body: some View {
        Form {
            Section {
                Toggle(SpokenWords.automatic, isOn: $isAutomatic)
                    .accessibilityIdentifier("read-aloud")
            } footer: {
                Text(SpokenWords.automaticDetail)
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(SpokenWords.rate)
                    Slider(value: $voices.rate, in: VoiceSettings.rates, step: VoiceSettings.rateStep) {
                        Text(SpokenWords.rate)
                    } minimumValueLabel: {
                        Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "hare.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("speaking-rate")
                }
                NavigationLink(SpokenWords.voice) { VoiceScreen(voices: voices) }
                    .accessibilityIdentifier("speaking-voice")
                SampleButton(voices: voices, reader: PhoneModel.shared.reader)
            }
        }
        .navigationTitle(SpokenWords.settings)
        .navigationBarTitleDisplayMode(.inline)
        .task { await voices.load() }
        .onDisappear { PhoneModel.shared.reader.stop() }
    }
}

/// The voice each language is read in. A touch picks one; the button lets it be heard.
private struct VoiceScreen: View {
    @ObservedObject var voices: VoiceSettings

    var body: some View {
        Form {
            Section {
                Picker(SpokenWords.language, selection: $voices.language) {
                    ForEach(voices.languages, id: \.self) { Text(VoiceSettings.name(of: $0)).tag($0) }
                }
                .accessibilityIdentifier("voice-language")
                SampleButton(voices: voices, reader: PhoneModel.shared.reader)
            }
            Section {
                row(SpokenWords.automaticVoice, id: "")
                ForEach(voices.voices) { row($0.title, id: $0.id) }
            } footer: {
                Text(SpokenWords.voiceDetail)
            }
        }
        .navigationTitle(SpokenWords.voice)
        .navigationBarTitleDisplayMode(.inline)
        // Again: one may have been downloaded since.
        .task { await voices.load() }
        .onDisappear { PhoneModel.shared.reader.stop() }
    }

    private func row(_ title: String, id: String) -> some View {
        Button {
            voices.voice = id
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if voices.voice == id { Image(systemName: "checkmark").foregroundStyle(Palette.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(voices.voice == id ? .isSelected : [])
    }
}
