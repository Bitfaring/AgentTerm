import AgentTermProtocol
import Foundation

/// What was written for a session and not sent yet.
final class Drafts {
    /// Kept on the phone, per Mac and session, so that leaving the terminal
    /// or closing the app does not lose a message half written. Not
    /// published: the field that shows it holds the text while it is typed.
    private var messages: [String: String] =
        PrivateFiles.read(Drafts.file).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    private static let file = "composeDrafts"

    /// What is written in answer to what an agent asks (#232), apart from
    /// the prompt: for that session and that question only, gone when the
    /// agent asks something else or nothing. In memory, as the question
    /// lasts only while the agent waits.
    private var answers: [String: (state: AgentState, text: String)] = [:]
    /// The choices ticked of a question that takes several, in the same way.
    private var ticked: [String: (state: AgentState, choices: Set<Int>)] = [:]

    /// The pictures put in a message, until it is sent. In memory: they are
    /// in the user's photos already.
    private var pictures: [String: [PictureToSend]] = [:]

    func pictures(_ key: String) -> [PictureToSend] { pictures[key] ?? [] }
    func setPictures(_ put: [PictureToSend], for key: String) { pictures[key] = put.isEmpty ? nil : put }

    /// Session numbers start over when the Mac's host is restarted, so the
    /// time the session began is part of what names it.
    static func key(mac: String, session: SessionInfo) -> String {
        "\(mac)/\(session.id)/\(Int(session.createdAt.timeIntervalSince1970))"
    }

    /// In a file of the app's own, not its preferences (#287).
    private func save() {
        if let data = try? JSONEncoder().encode(messages) { PrivateFiles.write(data, as: Self.file) }
    }

    func message(_ key: String) -> String { messages[key] ?? "" }

    func setMessage(_ text: String, for key: String) {
        guard messages[key] != (text.isEmpty ? nil : text) else { return }
        messages[key] = text.isEmpty ? nil : text
        save()
    }

    /// Drops what was written for sessions of this Mac that have ended, and
    /// what belonged to a Mac that is no longer paired under that name.
    func prune(mac: String, keeping sessions: [SessionInfo], paired: Set<String>) {
        let kept = Set(sessions.map { Self.key(mac: mac, session: $0) })
        func isKept(_ key: String) -> Bool {
            guard let owner = key.split(separator: "/").first.map(String.init), paired.contains(owner) else { return false }
            return owner != mac || kept.contains(key)
        }
        answers = answers.filter { isKept($0.key) }
        ticked = ticked.filter { isKept($0.key) }
        pictures = pictures.filter { isKept($0.key) }
        let before = messages.count
        messages = messages.filter { isKept($0.key) }
        if messages.count != before { save() }
    }

    func answer(_ key: String, to state: AgentState) -> String {
        answers[key].flatMap { $0.state == state ? $0.text : nil } ?? ""
    }

    func setAnswer(_ text: String, for key: String, to state: AgentState) {
        answers[key] = text.isEmpty ? nil : (state: state, text: text)
    }

    func ticked(_ key: String, of state: AgentState) -> Set<Int> { ticked[key].flatMap { $0.state == state ? $0.choices : nil } ?? [] }

    func setTicked(_ choices: Set<Int>, for key: String, of state: AgentState) {
        ticked[key] = choices.isEmpty ? nil : (state: state, choices: choices)
    }
}
