import AgentTermProtocol
import AgentTermTerminal
import AppKit
import Carbon.HIToolbox

/// Dictation into the terminal in front, and its agent's answer read aloud.
extension AppModel {
    /// Of the session in front, when its agent is done and told it.
    var answerInFront: String? { sessions.first { $0.id == selectedSession }?.state?.answer }

    func toggleDictation() {
        guard dictation.session == nil else { return dictation.finish() }
        guard status == .connected, let session = selectedSession else { return }
        reader.stop()
        reader.isHeld = true
        dictation.start(for: session) { [weak self] line in self?.controllers[session]?.type(Array(line.utf8)) }
    }

    func toggleReading() {
        if reader.isReading { return reader.stop() }
        if let answer = answerInFront { reader.read(answer) }
    }

    /// Return and Escape are dictation's while it listens; any other key
    /// ends it, and is typed after what was heard.
    func isTakenByDictation(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, dictation.session != nil, event.window?.canBecomeMain == true, !event.modifierFlags.contains(.command) else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: dictation.drop()
        case kVK_Return, kVK_ANSI_KeypadEnter: dictation.finish()
        default:
            dictation.finishAtOnce()
            return false
        }
        return true
    }

    /// The terminal is not in front any more: nobody sees what is heard, or
    /// what is read is of another session.
    func stopListening() {
        // Not while it gets ready: macOS asks for the microphone in a window
        // of its own, which takes the front.
        if dictation.dictation.phase == .listening { dictation.finish() }
    }

    func followSpeech() {
        dictation.dictation.$problem.compactMap { $0 }.sink { [weak self] in self?.notice = $0 }.store(in: &observers)
        reader.problems.sink { [weak self] in self?.notice = $0 }.store(in: &observers)
        dictation.$session.sink { [weak self] in if $0 == nil { self?.reader.isHeld = false } }.store(in: &observers)
    }
}
