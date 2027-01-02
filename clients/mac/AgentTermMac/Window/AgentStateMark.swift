import AgentTermProtocol
import Foundation

/// What is said of an agent's state (#3), in the list and on its tab.
enum AgentStateMark {
    /// What the agent asks, or said last, under its state's name.
    static func help(for session: SessionInfo) -> String {
        if session.mark == .working, let doing = session.activity?.words {
            let started: String
            if case .working(let since)? = session.state { started = "\nWorking since \(since.formatted(date: .omitted, time: .shortened))" } else { started = "" }
            return capitalized(doing) + started
        }
        guard let state = session.state else { return "" }
        switch state {
        case .working(let since): return "Working since \(since.formatted(date: .omitted, time: .shortened))"
        case .waitingForPermission(let question): return "Waiting for permission: \(question.text)"
        case .waitingForAnswer(let question):
            return "Waiting for an answer: \(question.headed)" + (question.choices.isEmpty ? "" : "\n" + question.choices.joined(separator: " · "))
        case .done(let said, let stopped): return capitalized(stopped?.name ?? "done") + (said.map { ": \($0)" } ?? "")
        }
    }

    private static func capitalized(_ words: String) -> String { words.prefix(1).uppercased() + words.dropFirst() }

    /// The label a session is read with, its state after its name.
    static func label(_ name: String, _ session: SessionInfo) -> String {
        session.doing.map { "\(name), \($0)" } ?? name
    }
}
