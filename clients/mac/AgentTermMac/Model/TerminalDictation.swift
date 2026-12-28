import AgentTermProtocol
import AgentTermTerminal
import Combine

/// Dictation into a terminal. What is heard changes until it is settled,
/// which a terminal cannot follow, so it is shown over the terminal and
/// typed into it when the user is done: without Return, so that nothing is
/// sent before it was read.
@MainActor
final class TerminalDictation: ObservableObject {
    let dictation = Dictation()
    /// The session it goes to, while it listens or gets ready to.
    @Published private(set) var session: SessionID?
    private(set) var heard = ""
    /// Told of each change of `heard`, which comes several times a second:
    /// only what shows it draws again.
    let heardChanges = ObservableObjectPublisher()

    func start(for session: SessionID, type: @escaping (String) -> Void) {
        dictation.stop()
        heard = ""
        self.session = session
        dictation.start(after: "") { [weak self] text in
            self?.heardChanges.send()
            self?.heard = text
        } ended: { [weak self] in
            guard let self else { return }
            let line = DictatedText.forTerminal(self.heard)
            self.heard = ""
            self.session = nil
            if !line.isEmpty { type(line) }
        }
    }

    /// What was heard is typed, once the last words are in; at once when asked again.
    func finish() {
        if dictation.phase == .finishing { dictation.stop() } else { dictation.finish() }
    }

    /// What was heard until now is typed, ahead of what the user types next.
    func finishAtOnce() { dictation.stop() }

    /// What was heard is forgotten.
    func drop() {
        heard = ""
        dictation.stop()
    }
}
