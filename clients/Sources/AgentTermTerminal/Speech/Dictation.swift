import AVFoundation
import AgentTermProtocol
import Speech

/// Listens for what the user says and writes it as text, on this device
/// alone: Apple's recognizer for it, from iOS 26 and macOS 26. On an older
/// one some languages, Vietnamese one of them, would need the sound sent to
/// Apple, so there is no dictation there (the owner's decision, 2026-12-28).
@MainActor
public final class Dictation: ObservableObject {
    public enum Phase: Equatable {
        case idle
        /// The language is being downloaded, or the microphone asked for.
        case gettingReady(String)
        case listening
        /// The microphone is off; the last words are still worked out.
        case finishing
    }

    @Published public private(set) var phase = Phase.idle
    /// Why it did not start, or stopped by itself.
    @Published public private(set) var problem: String?

    /// Whether this system can.
    public static var isThere: Bool {
        if #available(iOS 26.0, macOS 26.0, *) { return true }
        return false
    }
    /// The language picked in Settings; empty: the device's own.
    public static let chosenKey = "dictationLanguage"

    private var work: Task<Void, Never>?
    /// Which start the work belongs to: what an earlier one still says is dropped.
    private var turn = 0
    private var microphone: Microphone?
    private var ended: (() -> Void)?

    public init() {}

    public static func name(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// What can be listened for, in the order of the languages' names.
    public static func languages() async -> [String] {
        guard #available(iOS 26.0, macOS 26.0, *) else { return [] }
        return await DictationTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
            .sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending }
    }

    /// Writes what is said after `written`, and tells the whole text each
    /// time it changes, until `stop`; `ended` is told once, however it ends.
    public func start(after written: String, changed: @escaping (String) -> Void, ended: (() -> Void)? = nil) {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        stop()
        problem = nil
        turn += 1
        let own = turn
        self.ended = ended
        phase = .gettingReady("")
        work = Task { [weak self] in
            do {
                try await self?.listen(own, after: written, changed: changed)
            } catch is CancellationError {
            } catch let refusal as Refusal {
                self?.end(own, saying: refusal.words)
            } catch {
                self?.end(own, saying: DictationWords.failed(error.localizedDescription))
            }
            self?.end(own, saying: nil)
        }
    }

    /// How long the last words are waited for: they come within a few tenths of a second.
    private static let finishingLimit = Duration.seconds(2)

    /// The user is done: the last words, said a moment ago, still come.
    public func finish() {
        guard phase == .listening, let microphone else { return stop() }
        phase = .finishing
        microphone.stop()
        let own = turn
        Task { [weak self] in
            try? await Task.sleep(for: Self.finishingLimit)
            self?.end(own, saying: nil)
        }
    }

    /// At once: what was heard until now stays, what is still worked on is dropped.
    public func stop() {
        turn += 1
        work?.cancel()
        work = nil
        microphone?.stop()
        microphone = nil
        phase = .idle
        let ended = ended
        self.ended = nil
        ended?()
    }

    private func end(_ own: Int, saying words: String?) {
        guard own == turn else { return }
        problem = words
        stop()
    }

    private struct Refusal: Error { let words: String }

    @available(iOS 26.0, macOS 26.0, *)
    private func listen(_ own: Int, after written: String, changed: @escaping (String) -> Void) async throws {
        let chosen = UserDefaults.standard.string(forKey: Self.chosenKey)
        guard let language = DictationLanguage.pick(chosen: chosen, preferred: Locale.preferredLanguages, supported: await Self.languages()),
            let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: language))
        else { throw Refusal(words: DictationWords.noLanguage) }
        if TestSound.file == nil {
            guard await AVAudioApplication.requestRecordPermission() else { throw Refusal(words: DictationWords.noMicrophone) }
        }
        try Task.checkCancellation()

        let transcriber = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            guard own == turn else { return }
            phase = .gettingReady(Self.name(language))
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Refusal(words: DictationWords.noLanguage) }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (sound, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: sound)
        // Left while it got ready.
        guard own == turn, !Task.isCancelled else { return await analyzer.cancelAndFinishNow() }

        let microphone = Microphone()
        self.microphone = microphone
        do {
            if let file = TestSound.file {
                for piece in try TestSound.pieces(of: file, as: format) { feed.yield(AnalyzerInput(buffer: piece)) }
                microphone.standIn(ended: { feed.finish() })
            } else {
                try microphone.start(as: format, heard: { feed.yield(AnalyzerInput(buffer: $0)) }, ended: { feed.finish() })
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        phase = .listening
        // Sound that ends by itself, a call for one: what was said until then is settled.
        let finishing = Task {
            await microphone.untilEnded()
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        defer { finishing.cancel() }
        var said = DictatedText(after: written)
        do {
            for try await result in transcriber.results {
                guard own == turn else { break }
                said.hear(String(result.text.characters), isFinal: result.isFinal)
                changed(said.text)
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        await analyzer.cancelAndFinishNow()
    }
}

/// The sound of the microphone, in the form the recognizer takes.
private final class Microphone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var watches: [NSObjectProtocol] = []
    private let isOver = AsyncStream.makeStream(of: Void.self)
    private var ended: (() -> Void)?

    struct NoSound: LocalizedError {
        var errorDescription: String? { "the microphone gives no sound." }
    }

    @MainActor
    func start(as format: AVAudioFormat, heard: @escaping (AVAudioPCMBuffer) -> Void, ended: @escaping () -> Void) throws {
        self.ended = ended
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        let input = engine.inputNode
        let natural = input.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0, let converter = AVAudioConverter(from: natural, to: format) else {
            stop()
            throw NoSound()
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: natural) { buffer, _ in
            if let ready = Self.convert(buffer, with: converter, to: format) { heard(ready) }
        }
        engine.prepare()
        do { try engine.start() } catch {
            stop()
            throw error
        }
        // A call, Siri, or another microphone plugged in: it ends rather
        // than seem to listen while it hears nothing.
        let center = NotificationCenter.default
        watches = [center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in self?.stop() }]
        #if os(iOS)
        watches.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in self?.stop() })
        #endif
    }

    /// For a sound that comes from elsewhere.
    func standIn(ended: @escaping () -> Void) { self.ended = ended }

    func untilEnded() async { for await _ in isOver.stream {} }

    func stop() {
        guard let ended else { return }
        self.ended = nil
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        ended()
        isOver.continuation.finish()
        #if os(iOS)
        // What played before plays on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    fileprivate static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let room = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 16
        guard let ready = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
        var isGiven = false
        var problem: NSError?
        converter.convert(to: ready, error: &problem) { _, status in
            status.pointee = isGiven ? .noDataNow : .haveData
            defer { isGiven = true }
            return isGiven ? nil : buffer
        }
        return problem == nil && ready.frameLength > 0 ? ready : nil
    }
}

/// A sound file listened to in place of the microphone, for the tests: they
/// have nobody to speak, and must not ask for the microphone.
private enum TestSound {
    static let file = ProcessInfo.processInfo.environment["AGENTTERM_DICTATION_SOUND"].map(URL.init(fileURLWithPath:))

    static func pieces(of file: URL, as format: AVAudioFormat) throws -> [AVAudioPCMBuffer] {
        let sound = try AVAudioFile(forReading: file)
        guard let converter = AVAudioConverter(from: sound.processingFormat, to: format) else { throw Microphone.NoSound() }
        var pieces: [AVAudioPCMBuffer] = []
        while sound.framePosition < sound.length {
            guard let piece = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: 4096) else { throw Microphone.NoSound() }
            try sound.read(into: piece)
            guard piece.frameLength > 0 else { break }
            if let ready = Microphone.convert(piece, with: converter, to: format) { pieces.append(ready) }
        }
        return pieces
    }
}
