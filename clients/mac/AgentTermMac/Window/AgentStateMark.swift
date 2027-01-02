import AgentTermProtocol
import Foundation

/// What is said of an agent's state (#3), in the list and on its tab.
enum AgentStateMark {
    /// What the agent asks, or said last, under its state's name.
    static func help(for state: AgentState) -> String {
        switch state {
        case .working(let since): return "Working since \(since.formatted(date: .omitted, time: .shortened))"
        case .waitingForPermission(let question): return "Waiting for permission: \(question.text)"
        case .waitingForAnswer(let question):
            return "Waiting for an answer: \(question.headed)" + (question.choices.isEmpty ? "" : "\n" + question.choices.joined(separator: " · "))
        case .done(let said): return "Done" + (said.map { ": \($0)" } ?? "")
        }
    }

    /// The label a session is read with, its state after its name.
    static func label(_ name: String, _ session: SessionInfo) -> String {
        session.state.map { "\(name), \($0.name)" } ?? name
    }
}
