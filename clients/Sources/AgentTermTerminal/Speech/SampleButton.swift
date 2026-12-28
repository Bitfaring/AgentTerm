import AgentTermProtocol
import SwiftUI

/// Reads an answer made up for it, as an agent's would be, or stops that.
/// Only when it is pressed: what is picked before it makes no sound.
public struct SampleButton: View {
    @ObservedObject private var voices: VoiceSettings
    @ObservedObject private var reader: AnswerReader

    public init(voices: VoiceSettings, reader: AnswerReader) {
        self.voices = voices
        self.reader = reader
    }

    public var body: some View {
        Button {
            if reader.isReading { reader.stop() } else { voices.sample(with: reader) }
        } label: {
            Label(reader.isReading ? SpokenWords.stop : SpokenWords.sample, systemImage: reader.isReading ? "stop.fill" : "play.fill")
        }
        .disabled(voices.language.isEmpty)
        .accessibilityIdentifier("voice-sample")
    }
}
