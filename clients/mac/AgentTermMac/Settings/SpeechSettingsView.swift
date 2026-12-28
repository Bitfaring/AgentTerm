import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Settings > Dictation: the language listened for. Not listed before macOS
/// 26, as the microphone is not there.
struct DictationSettingsView: View {
    @AppStorage(Dictation.chosenKey) private var chosen = ""
    @State private var languages: [String] = []

    /// The Mac's own, as it would be picked now.
    private var own: String? { DictationLanguage.pick(chosen: nil, preferred: Locale.preferredLanguages, supported: languages) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHeader(symbol: "mic.fill", tint: .indigo, title: DictationWords.settings, subtitle: "Talk to the terminal instead of typing.")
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
        .padding(24)
        .frame(maxWidth: 680, alignment: .top)
        .frame(maxWidth: .infinity)
        .task { languages = await Dictation.languages() }
    }
}

/// Settings > Read Aloud: whether an agent's answers are read by themselves,
/// how fast and in which voice.
struct ReadAloudSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var voices = VoiceSettings()
    @AppStorage(AnswerReader.automaticKey) private var isAutomatic = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHeader(symbol: "speaker.wave.2.fill", tint: .orange, title: SpokenWords.settings, subtitle: "Hear what the agent answers.")
            SettingsCard {
                SettingSwitch(
                    SpokenWords.automatic, id: "read-aloud", detail: SpokenWords.automaticDetail,
                    help: "The speaker button over the terminal reads the last answer at any time, and stops it.", isOn: $isAutomatic)
                Divider().padding(.vertical, 10)
                HStack(spacing: 12) {
                    Text(SpokenWords.rate).font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 8)
                    Slider(value: $voices.rate, in: VoiceSettings.rates, step: VoiceSettings.rateStep) {
                        Text(SpokenWords.rate)
                    } minimumValueLabel: {
                        Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "hare.fill").foregroundStyle(.secondary)
                    } onEditingChanged: { isMoving in
                        if !isMoving { voices.sample(with: model.reader) }
                    }
                    .labelsHidden()
                    .frame(width: 260)
                    .accessibilityLabel(SpokenWords.rate)
                    .accessibilityIdentifier("speaking-rate")
                }
                Divider().padding(.vertical, 10)
                voice
            }
        }
        .padding(24)
        .frame(maxWidth: 680, alignment: .top)
        .frame(maxWidth: .infinity)
        .task { await voices.load() }
    }

    /// The voice of one language at a time.
    private var voice: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(SpokenWords.voice).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 8)
                Picker(SpokenWords.language, selection: $voices.language) {
                    ForEach(voices.languages, id: \.self) { Text(VoiceSettings.name(of: $0)).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 160)
                .accessibilityLabel(SpokenWords.language)
                .accessibilityIdentifier("voice-language")
                Picker(SpokenWords.voice, selection: $voices.voice) {
                    Text(SpokenWords.automaticVoice).tag("")
                    Divider()
                    ForEach(voices.voices) { Text($0.title).tag($0.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                .accessibilityLabel(SpokenWords.voice)
                .accessibilityIdentifier("speaking-voice")
            }
            HStack(alignment: .top, spacing: 12) {
                Text(SpokenWords.voiceDetail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                SampleButton(voices: voices, reader: model.reader)
            }
        }
    }
}

/// Reads an answer made up for it, as an agent's would be, or stops that.
private struct SampleButton: View {
    @ObservedObject var voices: VoiceSettings
    @ObservedObject var reader: AnswerReader

    var body: some View {
        Button {
            if reader.isReading { reader.stop() } else { voices.sample(with: reader) }
        } label: {
            Label(reader.isReading ? SpokenWords.stop : SpokenWords.sample, systemImage: reader.isReading ? "stop.fill" : "play.fill")
        }
        .disabled(voices.language.isEmpty)
        .accessibilityIdentifier("voice-sample")
    }
}
