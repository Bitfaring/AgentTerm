import Foundation

/// The two answers to an agent's permission that AgentTerm can give for the
/// user away from the session: once, never "always". No agent tells its
/// hooks its own list, so the host offers these only where it was tried what
/// each agent's list takes for them (`AgentAnswer`).
public enum PermissionChoice: String, CaseIterable, Sendable {
    case allow = "Allow"
    case deny = "Deny"

    /// The longest command that is offered with them: one that every
    /// notification shows whole, so that nothing is allowed unread.
    public static let longestCommand = 300
    /// The most lines of it, for the same reason.
    public static let mostLines = 8

    /// What stands before the command where an agent also says why it wants
    /// to run it.
    private static let commandMark = "\n$ "

    /// What an agent asks to run, with the two choices when all of it can be
    /// read where it is told.
    public static func question(command: String, reason: String? = nil) -> AgentQuestion {
        let reason = reason.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
        let text = reason.flatMap { $0.isEmpty ? nil : $0 + commandMark + command } ?? command
        return AgentQuestion(text: text, choices: isReadWhole(text) ? allCases.map(\.rawValue) : [])
    }

    /// Whether all of it is seen where it is told: short enough, and with no
    /// character that hides or reorders the others.
    private static func isReadWhole(_ text: String) -> Bool {
        text.count <= longestCommand && text.split(separator: "\n", omittingEmptySubsequences: false).count <= mostLines
            && !text.unicodeScalars.contains { $0 != "\n" && [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    }

    /// The command a question made by `question(command:reason:)` is about.
    public static func command(of question: AgentQuestion) -> String {
        question.text.range(of: commandMark).map { String(question.text[$0.upperBound...]) } ?? question.text
    }

    /// The choice that `text` is, when the state is a permission offered with
    /// the choices.
    public static func picked(_ text: String, in state: AgentState) -> PermissionChoice? {
        guard case .waitingForPermission(let question) = state, question.choices == allCases.map(\.rawValue) else { return nil }
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return allCases.first { $0.rawValue.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// Said when the agent's terminal does not show that question now.
    public static let notShown = "The agent's terminal does not show that question now, so nothing was sent. Open the session to answer it."
}
