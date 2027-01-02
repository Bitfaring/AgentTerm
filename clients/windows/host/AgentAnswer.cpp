#include "AgentAnswer.h"

#include <algorithm>
#include <set>

#include "QuestionForm.h"
#include "SentText.h"
#include "Text.h"

namespace agentterm {

namespace {

constexpr const char* kCommandMark = "\n$ ";

/// One that hides others or changes their order: Unicode's controls, formats and separators of lines.
bool Hides(uint32_t character) {
    constexpr std::pair<uint32_t, uint32_t> kRanges[] = {{0x00, 0x1F}, {0x7F, 0x9F}, {0xAD, 0xAD}, {0x600, 0x605}, {0x61C, 0x61C}, {0x6DD, 0x6DD}, {0x70F, 0x70F}, {0x890, 0x891}, {0x8E2, 0x8E2}, {0x180E, 0x180E},
        {0x200B, 0x200F}, {0x2028, 0x202E}, {0x2060, 0x206F}, {0xFEFF, 0xFEFF}, {0xFFF9, 0xFFFB}, {0x110BD, 0x110BD}, {0x110CD, 0x110CD}, {0x13430, 0x1345F}, {0x1BCA0, 0x1BCA3}, {0x1D173, 0x1D17A}, {0xE0000, 0xE007F}};
    return std::any_of(std::begin(kRanges), std::end(kRanges), [character](const auto& range) { return character >= range.first && character <= range.second; });
}

/// Whether all of it is seen where it is told.
bool IsReadWhole(const std::string& text) {
    constexpr size_t kLongest = 300;
    constexpr ptrdiff_t kMostLines = 8;
    if (Length(text) > kLongest || std::count(text.begin(), text.end(), '\n') >= kMostLines) return false;
    bool isPlain = true;
    ForEachCharacter(text, [&](uint32_t character, std::string_view) { isPlain = isPlain && (character == '\n' || !Hides(character)); });
    return isPlain;
}

std::vector<std::string> BareRows(std::string_view text) {
    std::vector<std::string> rows;
    for (const std::string& row : Split(text, '\n')) rows.push_back(WithoutSpaces(row));
    return rows;
}

/// One of the two lines Claude Code draws over and under a command.
bool IsEdge(const std::string& row) {
    constexpr std::string_view kDash = "╌";
    return !row.empty() && row.size() % kDash.size() == 0 && ReplaceAll(row, kDash, "").empty();
}

}

namespace permission {

AgentQuestion Question(const std::string& command, const std::string& reason) {
    std::string line;
    for (const std::string& part : Split(ReplaceAll(reason, "\r", "\n"), '\n'))
        if (!part.empty()) line += (line.empty() ? "" : " ") + part;
    const std::string text = line.empty() ? command : line + kCommandMark + command;
    return {text, IsReadWhole(text) ? std::vector<std::string>{kAllow, kDeny} : std::vector<std::string>{}};
}

std::string CommandOf(const AgentQuestion& question) {
    const size_t mark = question.text.find(kCommandMark);
    return mark == std::string::npos ? question.text : question.text.substr(mark + std::string_view(kCommandMark).size());
}

std::optional<std::string> Picked(const std::string& text, const AgentState& state) {
    if (state.kind != AgentState::Kind::Permission || state.question.choices != std::vector<std::string>{kAllow, kDeny}) return std::nullopt;
    for (const char* choice : {kAllow, kDeny})
        if (SameIgnoringCase(Trim(text), choice)) return choice;
    return std::nullopt;
}

}

namespace answer {

/// Which of the choices these words are.
static std::optional<int> PlaceOf(const std::string& words, const std::vector<std::string>& choices) {
    const std::string wanted = Trim(words);
    auto found = std::find(choices.begin(), choices.end(), wanted);
    if (found == choices.end()) found = std::find_if(choices.begin(), choices.end(), [&](const std::string& choice) { return SameIgnoringCase(Trim(choice), wanted); });
    return found == choices.end() ? std::nullopt : std::optional(int(found - choices.begin()));
}

std::optional<std::vector<std::string>> Steps(const std::optional<std::string>& agent, const AgentState& state, const std::string& text, bool takesPaste, const std::vector<std::string>& picked, const std::string& screen) {
    using Keys = std::vector<std::string>;
    // The first row, marked already, is "Yes" for this once; Escape says no.
    if (const auto choice = permission::Picked(text, state)) return Keys{*choice == permission::kAllow ? "\r" : "\x1b"};
    // A finished task's next instruction goes where the agent takes a prompt, which takes a long one
    // only as a paste. A question's own words are typed as they were tried.
    if (state.kind == AgentState::Kind::Done) return Keys{SentText(text, takesPaste), "\r"};
    if (state.kind != AgentState::Kind::Asking || (agent != "claude" && agent != "copilot" && agent != "agy")) return Keys{text, "\r"};
    const AgentQuestion& question = state.question;
    const bool mustBeSeen = question.of || question.TakesSeveral();
    if (question.choices.empty()) {
        if (mustBeSeen && !QuestionForm::IsShown(question, agent, screen)) return std::nullopt;
        return Keys{text, "\r"};
    }
    const bool hasWords = !Trim(text).empty();
    // Return alone would take the marked choice, whichever it is.
    if (!hasWords && (!question.TakesSeveral() || picked.empty())) return std::nullopt;
    const auto place = PlaceOf(text, question.choices);
    if (const auto form = QuestionForm::Read(question, agent, screen)) {
        // Typed after what is there, they would be one: the user ends it in the terminal.
        if (form->hasOwnWords && (question.TakesSeveral() || !place)) return std::nullopt;
        std::set<int> all;
        for (const std::string& one : picked)
            if (const auto found = PlaceOf(one, question.choices)) all.insert(*found);
        if (place) all.insert(*place);
        return form->Steps(all, place || !hasWords ? std::nullopt : std::optional(text), question.TakesSeveral(), *agent);
    }
    if (mustBeSeen) return std::nullopt;
    // The form is not recognized: the first choice is taken to be marked. None of the choices: the row
    // after them takes the user's own.
    const QuestionForm untouched{.choices = int(question.choices.size())};
    return untouched.Steps(place ? std::set<int>{*place} : std::set<int>{}, place ? std::nullopt : std::optional(text), false, *agent);
}

bool IsShown(const AgentQuestion& question, const std::optional<std::string>& agent, const std::string& screen) {
    if (agent != "claude" && agent != "codex") return false;
    const bool isClaude = agent == "claude";
    const std::string asks = isClaude ? "Do you want to proceed?" : "Would you like to run the following command?";
    const std::string marked = isClaude ? "❯1.Yes" : "›1.Yes,proceed";
    const size_t asked = screen.rfind(asks);
    if (asked == std::string::npos) return false;
    const auto below = BareRows(std::string_view(screen).substr(asked + asks.size()));
    const auto yes = std::find_if(below.begin(), below.end(), [&](const std::string& row) { return row.starts_with(marked); });
    // Both end with how to leave it: with anything under that, it is an earlier question, still on
    // the screen.
    const auto last = std::find_if(below.rbegin(), below.rend(), [](const std::string& row) { return !row.empty(); });
    if (yes == below.end() || last == below.rend() || last->find("esctocancel") == std::string::npos) return false;
    const std::string command = WithoutSpaces(permission::CommandOf(question));
    if (command.empty()) return false;
    const auto joined = [](auto from, auto to) {
        std::string text;
        for (; from != to; ++from) text += *from;
        return text;
    };
    if (isClaude) {
        // The command is in a box over the question, between two lines.
        const auto above = BareRows(std::string_view(screen).substr(0, asked));
        const auto bottom = std::find_if(above.rbegin(), above.rend(), IsEdge);
        if (bottom == above.rend() || !std::all_of(above.rbegin(), bottom, [](const std::string& row) { return row.empty(); })) return false;
        const auto top = std::find_if(bottom + 1, above.rend(), IsEdge);
        if (top == above.rend()) return false;
        return joined(top.base(), bottom.base() - 1) == command;
    }
    // The command is between the question and its rows, after a "$".
    const auto start = std::find_if(below.begin(), yes, [](const std::string& row) { return row.starts_with('$'); });
    return start != yes && joined(start, yes) == "$" + command;
}

}

}
