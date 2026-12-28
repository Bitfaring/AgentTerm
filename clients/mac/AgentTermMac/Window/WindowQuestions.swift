import AgentTermProtocol
import AppKit

/// What the window asks before it ends something, and what it says when
/// something went wrong: one at a time, hanging from the window.
@MainActor
final class WindowQuestions {
    private let model: AppModel
    private unowned let window: NSWindow
    private var isAsking = false

    init(model: AppModel, window: NSWindow) {
        self.model = model
        self.window = window
    }

    func update() {
        guard !isAsking else { return }
        if let session = model.pendingEnd {
            ask(CloseWords.endQuestion(session.displayName), CloseWords.endMessage, CloseWords.endButton) { [model] ends in
                model.pendingEnd = nil
                if ends { model.close(session.id) }
            }
        } else if let request = model.pendingCloseRequest {
            let count = model.sessionsEnded(by: request).count
            let kept = request.keepTab != nil
            ask(
                "End \(count) \(count == 1 ? "session" : "sessions") and close \(kept ? "every other tab" : "every tab")?",
                "What is running in the terminals stops.", "End Sessions and Close"
            ) { [model] ends in
                model.pendingCloseRequest = nil
                if ends { model.closeTabsConfirmed(request) }
            }
        } else if model.isAskingToRestartHost {
            askToRestart { [model] in model.isAskingToRestartHost = false }
        } else if let notice = model.notice {
            let alert = NSAlert()
            alert.messageText = "AgentTerm"
            alert.informativeText = notice
            alert.addButton(withTitle: "OK")
            show(alert) { [model] _ in model.notice = nil }
        }
    }

    /// Before the host that is running is stopped, and its sessions with it.
    func askToRestart(answered: @escaping () -> Void = {}) {
        let count = model.sessions.count
        var question = "Restart the host?", which = "The running host"
        if case .otherCopysHost = model.host.other { (question, which) = ("Restart the host with this app's own?", "The other host") }
        if count > 0 { question = "Restart the host and end \(count) \(count == 1 ? "session" : "sessions")?" }
        ask(question, "\(which) is stopped and this app's own is started. Whatever runs in its sessions stops.", "Restart Host") { [model] restarts in
            answered()
            if restarts { model.restartHostInUse() }
        }
    }

    /// A question whose first button does what cannot be taken back.
    func ask(_ question: String, _ detail: String, _ button: String, answered: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = detail
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        show(alert) { answered($0 == .alertFirstButtonReturn) }
    }

    private func show(_ alert: NSAlert, answered: @escaping (NSApplication.ModalResponse) -> Void) {
        isAsking = true
        alert.window.appearance = window.appearance
        alert.beginSheetModal(for: window) { [weak self] response in
            answered(response)
            self?.isAsking = false
            self?.update()
        }
    }
}
