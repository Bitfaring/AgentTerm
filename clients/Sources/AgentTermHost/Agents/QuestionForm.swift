#if os(macOS)
import AgentTermProtocol
import Foundation

/// The form an agent asks its questions with, as its terminal shows it now:
/// which row is marked and which choices are ticked. What is typed to answer
/// goes from there, as someone may have moved in it, and Copilot CLI marks
/// the choice its agent proposes, not the first (#382).
///
/// Tried on 2027-01-02 with Claude Code 2.1.358, Antigravity CLI 1.6.7 and
/// Copilot CLI 1.0.129, in terminals 100 and 44 columns wide.
struct QuestionForm: Equatable {
    /// Which choices are ticked, where it takes several.
    var ticked: Set<Int> = []
    /// The marked row: a choice by its number, then the row for the user's
    /// own words, then Claude Code's "Next" or "Submit".
    var marked: Int
    var choices: Int
    /// Words of the user's own are in it already, typed in the terminal.
    var hasOwnWords = false

    private var own: Int { choices }
    private var next: Int { choices + 1 }

    /// The form of this question, when the terminal shows it; nil for
    /// another, and for what is not recognized.
    static func read(_ question: AgentQuestion, agent: String?, on screen: String) -> QuestionForm? {
        guard let agent, let signs = Signs.of[agent], !question.choices.isEmpty else { return nil }
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false).map { Row(String($0), signs: signs) }
        let isNumbered = signs.isNumbered
        func isRow(_ row: Row, _ number: Int) -> Bool { !isNumbered || row.number == number + 1 }
        func isEmptyOwn(_ row: Row) -> Bool { signs.own.contains { row.text.hasPrefix($0) } }
        // By its number alone once something was written there.
        guard
            let own = rows.lastIndex(where: { isRow($0, question.choices.count) && isEmptyOwn($0) })
                ?? (isNumbered ? rows.lastIndex { $0.number == question.choices.count + 1 } : nil)
        else { return nil }
        // Upwards from there: a choice may take several rows, and have some
        // that say more of it.
        var found: [Int: Row] = [:]
        var top = own
        for number in question.choices.indices.reversed() {
            let label = bare(question.choices[number])
            guard let index = rows[..<top].lastIndex(where: { isRow($0, number) && $0.isChoice && !$0.text.isEmpty && label.hasPrefix($0.text) }) else { return nil }
            found[number] = rows[index]
            top = index
        }
        guard signs.asks(question, rows[..<top].map(\.line)) else { return nil }
        let marks =
            question.choices.indices.filter { found[$0]?.isMarked == true } + (rows[own].isMarked ? [question.choices.count] : [])
            + (rows[(own + 1)...].contains { $0.isMarked && signs.next.contains($0.text) } ? [question.choices.count + 1] : [])
        guard let marked = marks.first, marks.count == 1 else { return nil }
        return QuestionForm(
            ticked: Set(question.choices.indices.filter { found[$0]?.isTicked == true }), marked: marked, choices: question.choices.count,
            hasOwnWords: !isEmptyOwn(rows[own]))
    }

    /// Whether the terminal shows this question of a form: one with no
    /// choices, which takes words alone, too.
    static func shows(_ question: AgentQuestion, agent: String?, on screen: String) -> Bool {
        guard question.choices.isEmpty else { return read(question, agent: agent, on: screen) != nil }
        guard let agent, let signs = Signs.of[agent] else { return false }
        return signs.asks(question, screen.split(separator: "\n").map { Row(String($0), signs: signs).line })
    }

    /// Whether Claude Code shows the answers to several questions together,
    /// with "Submit answers" marked, which takes one more Return.
    static func asksToSubmit(agent: String?, on screen: String) -> Bool {
        guard agent == "claude" else { return false }
        let rows = screen.split(separator: "\n").map { bare(String($0)) }
        guard let submit = rows.lastIndex(where: { $0 == "❯1.Submitanswers" }), submit + 1 < rows.count else { return false }
        return rows[submit + 1] == "2.Cancel"
    }

    /// What to type to answer with these choices, and with words of the
    /// user's own when there are any.
    func steps(picked: Set<Int>, own words: String?, several: Bool, agent: String) -> [String] {
        var at = marked
        var steps: [String] = []
        func go(to row: Int) {
            guard row != at else { return }
            steps.append(String(repeating: row > at ? AgentAnswer.down : AgentAnswer.up, count: abs(row - at)))
            at = row
        }
        if several {
            let toggle = agent == "claude" ? "\r" : " "
            for choice in 0..<choices where picked.contains(choice) != ticked.contains(choice) {
                go(to: choice)
                steps.append(toggle)
            }
        } else if let choice = picked.first {
            go(to: choice)
            return steps + ["\r"]
        }
        if let words {
            go(to: own)
            // Antigravity opens a field for them.
            if agent == "agy" { steps.append("\r") }
            steps.append(words)
        } else if at == own, agent != "claude" {
            // There, Return asks for words.
            go(to: 0)
        }
        if several, agent == "claude" { go(to: next) }
        return steps + ["\r"]
    }

    /// Without spaces and line ends, which a terminal's width decides, the
    /// line Claude Code draws along a question of several rows, and the
    /// arrows of Copilot CLI's tabs.
    fileprivate static func bare(_ text: String) -> String { String(text.filter { !$0.isWhitespace && !"│←→".contains($0) }) }

    /// How an agent draws its form.
    private struct Signs {
        var mark: Character
        /// The row for words of the user's own, and the one that goes on.
        var own: [String]
        var next: [String] = []
        var isNumbered = true

        static let of = [
            "claude": Signs(mark: "❯", own: ["Typesomething"], next: ["Next", "Submit"]),
            "agy": Signs(mark: ">", own: ["Write-in"]),
            "copilot": Signs(mark: "❯", own: ["Other(typeyouranswer"], isNumbered: false),
        ]

        /// Whether what is over the choices asks this question.
        func asks(_ question: AgentQuestion, _ above: [String]) -> Bool {
            let text = QuestionForm.bare(question.text)
            switch mark {
            case ">":
                // "Question 2/3: Which toppings?"
                guard let start = above.lastIndex(where: { $0.hasPrefix("Question") && $0.dropFirst(8).first?.isNumber == true }) else { return question.of == nil }
                let asked = above[start...].joined()
                return asked.hasSuffix(text) && (question.of == nil || asked.hasPrefix("Question\(question.number ?? 1)/\(question.of ?? 1):"))
            case _ where !isNumbered:
                guard let start = above.lastIndex(where: { $0.contains("Copilotneedsinformation") }) else { return false }
                // The question shown is the tab in brackets.
                return question.of == nil || above[start...].joined().contains("[" + text + "]")
            default:
                let start = above.lastIndex { !$0.isEmpty && $0.allSatisfy { $0 == "─" } }.map { $0 + 1 } ?? above.startIndex
                return above[start...].joined().hasSuffix(text)
            }
        }
    }

    /// A row of the terminal, told apart.
    private struct Row {
        /// All of it, bare.
        var line: String
        var isMarked = false
        var number: Int?
        var isTicked: Bool?
        /// What is left: the words.
        var text: String
        /// A row of the form, not one that goes on from the one before.
        var isChoice: Bool

        init(_ row: String, signs: Signs) {
            line = QuestionForm.bare(row)
            var rest = line[...]
            if rest.first == signs.mark {
                isMarked = true
                rest = rest.dropFirst()
            }
            if signs.isNumbered, let dot = rest.firstIndex(of: "."), let number = Int(rest[..<dot]) {
                self.number = number
                rest = rest[rest.index(after: dot)...]
            }
            if rest.first == "[", let end = rest.firstIndex(of: "]"), rest.distance(from: rest.startIndex, to: end) <= 2 {
                isTicked = rest.distance(from: rest.startIndex, to: end) == 2
                rest = rest[rest.index(after: end)...]
            } else if !signs.isNumbered, let sign = rest.first, "•✓".contains(sign) {
                isTicked = sign == "✓"
                rest = rest.dropFirst()
            }
            if rest.last == "…" { rest = rest.dropLast() }
            text = String(rest)
            isChoice = !signs.isNumbered || number != nil
        }
    }
}

/// The questions an agent asked together, and which of them it is at. Its
/// hooks tell of them once, all at once: which one is shown is read off its
/// terminal, whoever answered the one before (#382).
struct AskedQuestions: Equatable {
    let questions: [AgentQuestion]
    var index = 0
    /// The last was answered from a device: what the agent shows after it,
    /// to submit them all, is taken for the user.
    var isToBeSubmitted = false
    /// Those answered from a device.
    var answered: Set<Int> = []

    var current: AgentQuestion { questions[index] }

    /// What the terminal shows now.
    enum Shown: Equatable {
        case question(Int)
        case submit
        case nothing
    }

    /// Whether none was passed over: answered from a device, or ticked in the
    /// line of their headers.
    func isComplete(on screen: String) -> Bool {
        if answered.count == questions.count { return true }
        let rows = screen.split(separator: "\n").map { QuestionForm.bare(String($0)) }
        guard let line = rows.lastIndex(where: { !$0.isEmpty && $0.allSatisfy { $0 == "─" } }), let end = rows[line...].firstIndex(where: { $0.hasSuffix("Submit") })
        else { return false }
        return rows[line...end].joined().filter { $0 == "✔" }.count == questions.count
    }

    /// The one it was at first, then the others.
    func shown(agent: String?, on screen: String) -> Shown {
        if QuestionForm.asksToSubmit(agent: agent, on: screen) { return .submit }
        let order = [index] + questions.indices.filter { $0 != index }
        return order.first { QuestionForm.shows(questions[$0], agent: agent, on: screen) }.map(Shown.question) ?? .nothing
    }
}
#endif
