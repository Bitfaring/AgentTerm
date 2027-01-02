#if os(macOS)
import AgentTermProtocol
import Foundation

/// How an answer given away from the session, in a notification's reply or
/// with one of its buttons (#22, #55), is typed into the agent's terminal.
///
/// An agent that asks a question with choices shows a list, with the first
/// choice marked, and takes Return as choosing the one that is marked. So
/// text and Return, which is right for a prompt, answers such a question
/// with its first choice whatever the text says. What each agent's list
/// takes was tried with the real agents (Claude Code 2.1, Copilot CLI,
/// Antigravity CLI 1.5): Down moves the mark and Return chooses; the row
/// after the last choice ("Type something.", "Other", "Write-in...") takes
/// an answer of the user's own, typed there and sent with Return, after a
/// Return of its own in Antigravity. Which row is marked is read off the
/// terminal (`QuestionForm`).
public enum AgentAnswer {
    static let down = "\u{1b}[B"
    static let up = "\u{1b}[A"

    /// What to type, in steps a moment apart, as a person types it: an
    /// agent takes text that arrives with its Return as pasted.
    ///
    /// - Parameters:
    ///   - agent: The agent's id, nil for another program.
    ///   - state: What the agent asks, which the answer is to.
    ///   - text: The answer: one of the question's choices, or the user's
    ///     own words.
    ///   - picked: The choices, for a question that takes several; `text` is
    ///     then what the user adds of their own, or empty.
    ///   - screen: What the agent's terminal shows now.
    ///   - bracketedPaste: Whether the program asked the terminal for
    ///     bracketed paste (mode 2004).
    /// - Returns: Nil when it is not to be typed: the question is one of
    ///   several, or takes several choices, and the terminal does not show it.
    public static func steps(
        agent: String?, state: AgentState, text: String, picked: [String] = [], screen: String = "", bracketedPaste: Bool = false
    ) -> [String]? {
        // The first row, marked already, is "Yes" for this once; Escape says
        // no. Tried on 2026-12-26 with Claude Code 2.1.358 and Codex 0.180.0.
        if let choice = PermissionChoice.picked(text, in: state) { return [choice == .allow ? "\r" : "\u{1b}"] }
        // A finished task's next instruction goes where the agent takes a
        // prompt, which takes a long one only as a paste (`SentText`). A
        // question's own words are typed as they were tried.
        if case .done = state { return [SentText.text(text, bracketedPaste: bracketedPaste), "\r"] }
        guard case .waitingForAnswer(let question) = state, let agent, ["claude", "copilot", "agy"].contains(agent) else { return [text, "\r"] }
        let mustBeSeen = question.of != nil || question.takesSeveral
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.choices.isEmpty else {
            return mustBeSeen && !QuestionForm.shows(question, agent: agent, on: screen) ? nil : [text, "\r"]
        }
        // Return alone would take the marked choice, whichever it is.
        guard !wanted.isEmpty || question.takesSeveral && !picked.isEmpty else { return nil }
        let index = place(of: wanted, in: question.choices)
        if let form = QuestionForm.read(question, agent: agent, on: screen) {
            // Typed after what is there, they would be one: the user ends it
            // in the terminal.
            if form.hasOwnWords, question.takesSeveral || index == nil { return nil }
            let all = Set(picked.compactMap { place(of: $0, in: question.choices) } + [index].compactMap(\.self))
            return form.steps(picked: all, own: index == nil && !wanted.isEmpty ? text : nil, several: question.takesSeveral, agent: agent)
        }
        guard !mustBeSeen else { return nil }
        if let index {
            // The first choice is marked already.
            return (index == 0 ? [] : [String(repeating: down, count: index)]) + ["\r"]
        }
        // None of the choices: the row after them takes the user's own.
        let toOwn = String(repeating: down, count: question.choices.count)
        return [toOwn] + (agent == "agy" ? ["\r"] : []) + [text, "\r"]
    }

    private static func place(of wanted: String, in choices: [String]) -> Int? {
        choices.firstIndex(of: wanted)
            ?? choices.firstIndex { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// Whether the agent's terminal shows, now, its question for leave to
    /// run this command, with "Yes" marked. An agent can ask for several
    /// commands at once and shows them one after another, and tells nothing
    /// when one is refused in the terminal: without this, Allow could allow
    /// another command, or send what is being written in its prompt.
    ///
    /// Anything not recognized is not shown: the session is opened instead.
    static func shows(_ question: AgentQuestion, agent: String?, on screen: String) -> Bool {
        let asks: String
        let marked: String
        switch agent {
        case "claude": (asks, marked) = ("Do you want to proceed?", "❯1.Yes")
        case "codex": (asks, marked) = ("Would you like to run the following command?", "›1.Yes,proceed")
        default: return false
        }
        guard let asked = screen.range(of: asks, options: .backwards) else { return false }
        let below = screen[asked.upperBound...].split(separator: "\n").map { bare($0) }
        // Both end with how to leave it: with anything under that, it is an
        // earlier question, still on the screen.
        guard let yes = below.firstIndex(where: { $0.hasPrefix(marked) }), below.last(where: { !$0.isEmpty })?.contains("esctocancel") == true else { return false }
        let command = bare(PermissionChoice.command(of: question)[...])
        guard !command.isEmpty else { return false }
        if agent == "claude" {
            // The command is in a box over the question, between two lines.
            let above = screen[..<asked.lowerBound].split(separator: "\n").map { bare($0) }
            let isEdge = { (row: String) in !row.isEmpty && row.allSatisfy { $0 == "╌" } }
            guard let bottom = above.lastIndex(where: isEdge), above[(bottom + 1)...].allSatisfy(\.isEmpty),
                let top = above[..<bottom].lastIndex(where: isEdge)
            else { return false }
            return above[(top + 1)..<bottom].joined() == command
        }
        // The command is between the question and its rows, after a "$".
        guard let start = below[..<yes].firstIndex(where: { $0.hasPrefix("$") }) else { return false }
        return below[start..<yes].joined() == "$" + command
    }

    /// Without spaces and line ends, which a terminal's width decides.
    private static func bare(_ text: Substring) -> String { String(text.filter { !$0.isWhitespace }) }
}
#endif
