import Foundation

/// What the agent in a session is doing, as the agent says it itself
/// through its hooks (#3). The host works it out and tells every client in
/// `SessionInfo.state`. A session whose state is not known, a shell above
/// all, has none: nothing is shown rather than a guess.
public enum AgentState: Codable, Equatable, Hashable, Sendable {
    /// Thinking, running a tool, writing: since when.
    case working(since: Date)
    /// It asks whether it may do one thing: run a command, change a file.
    case waitingForPermission(AgentQuestion)
    /// It asked the user a question, or offers a choice that is not a
    /// permission.
    case waitingForAnswer(AgentQuestion)
    /// It finished its turn and waits for the next instruction, with the
    /// end of what it said when the agent tells it; or its turn ended before
    /// that, and why (`stopped`), which earlier apps take for done.
    case done(said: String?, stopped: AgentStop? = nil)

    /// Its mark, as `AgentCard.Kind` has it.
    public var symbol: String { AgentCard.Kind(self).symbol }

    /// In words, for VoiceOver and for a tooltip.
    public var name: String {
        switch self {
        case .working: return "working"
        case .waitingForPermission: return "waiting for permission"
        case .waitingForAnswer: return "waiting for an answer"
        case .done(_, let stopped): return stopped?.name ?? "done"
        }
    }

    /// It waits for the user: a permission or an answer.
    public var isWaiting: Bool {
        switch self {
        case .waitingForPermission, .waitingForAnswer: return true
        case .working, .done: return false
        }
    }

    /// What it said at the end of its turn, when it is done and told it.
    public var answer: String? {
        if case .done(let said?, nil) = self, !said.isEmpty { return said }
        return nil
    }

    /// Why its turn ended early, when it did.
    public var stopped: AgentStop? { if case .done(_, let stopped) = self { return stopped } else { return nil } }

    public var isWorking: Bool { if case .working = self { return true } else { return false } }
}

/// What an agent asks, in its own words.
public struct AgentQuestion: Codable, Equatable, Hashable, Sendable {
    /// The question, or what it wants permission for.
    public var text: String
    /// The choices it offers, when the agent says which. Empty when it does
    /// not: then the session is opened to answer.
    public var choices: [String]
    /// Which it is of those the agent asks together, from 1, and how many
    /// they are: they are asked one after another, and the answer to the last
    /// submits them all (#382). Nil for one asked alone.
    public var number: Int?
    public var of: Int?
    /// It takes several of its choices. Nil when it takes one.
    public var several: Bool?
    /// What the agent says more of each choice, in their order, empty where
    /// it says nothing. Nil when it says nothing of any.
    public var details: [String]?

    public init(text: String, choices: [String] = [], number: Int? = nil, of: Int? = nil, several: Bool? = nil, details: [String]? = nil) {
        self.text = text
        self.choices = choices
        self.number = number
        self.of = of
        self.several = several
        self.details = details
    }

    /// As an app from before 2.0 knows it: without its number, whether it
    /// takes several and what is said of the choices.
    var plain: AgentQuestion { AgentQuestion(text: text, choices: choices) }

    public func detail(ofChoice index: Int) -> String? {
        guard let details, details.indices.contains(index), !details[index].isEmpty else { return nil }
        return details[index]
    }

    public var takesSeveral: Bool { several == true }

    /// "Question 2 of 3", "Takes several answers"; nil for one that is asked
    /// alone and takes one.
    public var heading: String? {
        let parts = [place, takesSeveral ? "Takes several answers" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Which it is of those asked together: "Question 2 of 3".
    public var place: String? {
        guard let number, let of else { return nil }
        return "Question \(number) of \(of)"
    }

    /// The question under its heading.
    public var headed: String { [heading, text.isEmpty ? nil : text].compactMap(\.self).joined(separator: "\n") }

    /// Whether `other`, sent back by a device, names this question, from an
    /// earlier app too.
    public func isNamed(by other: AgentQuestion) -> Bool { other == self || other == plain }
}

extension AgentState {
    /// Whether `other`, the state a device answers, is this one, from an
    /// earlier app too.
    public func isNamed(by other: AgentState) -> Bool { other == self || other == plain }

    /// As an app from before 2.0 knows it.
    var plain: AgentState {
        switch self {
        case .waitingForAnswer(let question): return .waitingForAnswer(question.plain)
        case .done(let said, _): return .done(said: said)
        case .working, .waitingForPermission: return self
        }
    }
}
