#include "QuestionForm.h"

#include <algorithm>
#include <charconv>
#include <cstdlib>
#include <map>

#include "Text.h"

namespace agentterm {

namespace {

/// Without spaces and line ends, which a terminal's width decides, the line Claude Code draws along a
/// question of several rows, and the arrows of Copilot CLI's tabs.
std::string Bare(std::string_view text) {
    std::string bare = WithoutSpaces(text);
    for (const char* drawn : {"│", "←", "→"}) bare = ReplaceAll(std::move(bare), drawn, "");
    return bare;
}

bool IsDigit(char character) { return character >= '0' && character <= '9'; }

/// How an agent draws its form.
struct Signs {
    std::string mark;
    /// The row for words of the user's own, and the one that goes on.
    std::string own;
    std::vector<std::string> next;
    bool isNumbered = true;

    static const Signs* Of(const std::optional<std::string>& agent) {
        static const std::map<std::string, Signs> kSigns = {
            {"claude", {"❯", "Typesomething", {"Next", "Submit"}}},
            {"agy", {">", "Write-in", {}}},
            {"copilot", {"❯", "Other(typeyouranswer", {}, false}},
        };
        const auto found = agent ? kSigns.find(*agent) : kSigns.end();
        return found == kSigns.end() ? nullptr : &found->second;
    }
};

/// A row of the terminal, told apart.
struct Row {
    /// All of it, bare.
    std::string line;
    bool isMarked = false, isTicked = false;
    std::optional<int> number;
    /// What is left: the words.
    std::string text;
    /// A row of the form, not one that goes on from the one before.
    bool isChoice = false;

    Row(const std::string& row, const Signs& signs) : line(Bare(row)) {
        std::string_view rest = line;
        const auto takes = [&rest](std::string_view sign) {
            const bool isThere = rest.starts_with(sign);
            if (isThere) rest.remove_prefix(sign.size());
            return isThere;
        };
        isMarked = takes(signs.mark);
        if (const size_t dot = rest.find('.'); signs.isNumbered && dot != std::string_view::npos) {
            int value = 0;
            const char* end = rest.data() + dot;
            if (const auto read = std::from_chars(rest.data(), end, value); read.ec == std::errc() && read.ptr == end) number = value, rest.remove_prefix(dot + 1);
        }
        const size_t end = rest.starts_with('[') ? rest.find(']') : std::string_view::npos;
        if (end != std::string_view::npos && Length(rest.substr(1, end - 1)) <= 1) {
            isTicked = end > 1;
            rest.remove_prefix(end + 1);
        } else if (!signs.isNumbered) {
            isTicked = takes("✓");
            if (!isTicked) takes("•");
        }
        constexpr std::string_view kCut = "…";
        if (rest.ends_with(kCut)) rest.remove_suffix(kCut.size());
        text = rest;
        isChoice = !signs.isNumbered || number;
    }
};

std::vector<Row> RowsOf(const std::string& screen, const Signs& signs) {
    std::vector<Row> rows;
    for (const std::string& row : Split(screen, '\n')) rows.emplace_back(row, signs);
    return rows;
}

/// A line drawn across the terminal.
bool IsLine(const std::string& row) { return !row.empty() && ReplaceAll(row, "─", "").empty(); }

/// Whether what is over the choices, the rows before `end`, asks this question.
bool Asks(const std::vector<Row>& rows, size_t end, const AgentQuestion& question, const Signs& signs) {
    /// The rows from the last one that is so, joined; nothing when none is.
    const auto joinedFrom = [&](auto isStart) -> std::optional<std::string> {
        size_t start = end;
        while (start > 0 && !isStart(rows[start - 1].line)) --start;
        if (start == 0) return std::nullopt;
        std::string text;
        for (size_t at = start - 1; at < end; ++at) text += rows[at].line;
        return text;
    };
    const std::string text = Bare(question.text);
    if (signs.mark == ">") {
        // "Question 2/3: Which toppings?"
        constexpr std::string_view kQuestion = "Question";
        const auto asked = joinedFrom([&](const std::string& row) { return row.starts_with(kQuestion) && row.size() > kQuestion.size() && IsDigit(row[kQuestion.size()]); });
        if (!asked) return !question.of;
        const std::string place = std::string(kQuestion) + std::to_string(question.number.value_or(1)) + "/" + std::to_string(question.of.value_or(1)) + ":";
        return asked->ends_with(text) && (!question.of || asked->starts_with(place));
    }
    if (!signs.isNumbered) {
        const auto asked = joinedFrom([](const std::string& row) { return row.find("Copilotneedsinformation") != std::string::npos; });
        // The question shown is the tab in brackets.
        return asked && (!question.of || asked->find("[" + text + "]") != std::string::npos);
    }
    std::string asked;
    for (size_t at = 0; at < end; ++at) asked = IsLine(rows[at].line) ? std::string() : asked + rows[at].line;
    return asked.ends_with(text);
}

}

std::optional<QuestionForm> QuestionForm::Read(const AgentQuestion& question, const std::optional<std::string>& agent, const std::string& screen) {
    const Signs* signs = Signs::Of(agent);
    if (!signs || question.choices.empty()) return std::nullopt;
    const std::vector<Row> rows = RowsOf(screen, *signs);
    const int count = int(question.choices.size());
    const auto isRow = [&](const Row& row, int number) { return !signs->isNumbered || row.number == number + 1; };
    /// The last before `end` that is so; nothing when none is.
    const auto lastBefore = [&](size_t end, auto isIt) -> std::optional<size_t> {
        while (end > 0)
            if (isIt(rows[--end])) return end;
        return std::nullopt;
    };
    const auto isEmptyOwn = [&](const Row& row) { return row.text.starts_with(signs->own); };
    auto own = lastBefore(rows.size(), [&](const Row& row) { return isRow(row, count) && isEmptyOwn(row); });
    // By its number alone once something was written there.
    if (!own && signs->isNumbered) own = lastBefore(rows.size(), [&](const Row& row) { return isRow(row, count); });
    if (!own) return std::nullopt;

    QuestionForm form{.choices = count, .hasOwnWords = !isEmptyOwn(rows[*own])};
    std::vector<int> marks;
    // Upwards from there: a choice may take several rows, and have some that say more of it.
    size_t top = *own;
    for (int number = count - 1; number >= 0; --number) {
        const std::string label = Bare(question.choices[size_t(number)]);
        const auto found = lastBefore(top, [&](const Row& row) { return isRow(row, number) && row.isChoice && !row.text.empty() && label.starts_with(row.text); });
        if (!found) return std::nullopt;
        top = *found;
        if (rows[top].isMarked) marks.push_back(number);
        if (rows[top].isTicked) form.ticked.insert(number);
    }
    if (!Asks(rows, top, question, *signs)) return std::nullopt;
    if (rows[*own].isMarked) marks.push_back(count);
    if (std::any_of(rows.begin() + ptrdiff_t(*own) + 1, rows.end(), [&](const Row& row) { return row.isMarked && std::find(signs->next.begin(), signs->next.end(), row.text) != signs->next.end(); })) marks.push_back(count + 1);
    if (marks.size() != 1) return std::nullopt;
    form.marked = marks.front();
    return form;
}

bool QuestionForm::IsShown(const AgentQuestion& question, const std::optional<std::string>& agent, const std::string& screen) {
    if (!question.choices.empty()) return Read(question, agent, screen).has_value();
    const Signs* signs = Signs::Of(agent);
    if (!signs) return false;
    const std::vector<Row> rows = RowsOf(screen, *signs);
    return Asks(rows, rows.size(), question, *signs);
}

bool QuestionForm::AsksToSubmit(const std::optional<std::string>& agent, const std::string& screen) {
    if (agent != "claude") return false;
    std::vector<std::string> rows;
    for (const std::string& row : Split(screen, '\n'))
        if (!row.empty()) rows.push_back(Bare(row));
    const auto submit = std::find(rows.rbegin(), rows.rend(), "❯1.Submitanswers");
    return submit != rows.rend() && submit != rows.rbegin() && *(submit - 1) == "2.Cancel";
}

std::vector<std::string> QuestionForm::Steps(const std::set<int>& picked, const std::optional<std::string>& words, bool isSeveral, const std::string& agent) const {
    constexpr const char* kUp = "\x1b[A";
    constexpr const char* kDown = "\x1b[B";
    const int own = choices, next = choices + 1;
    const bool isClaude = agent == "claude";
    int at = marked;
    std::vector<std::string> steps;
    const auto go = [&](int row) {
        if (row == at) return;
        std::string keys;
        for (int moves = std::abs(row - at); moves > 0; --moves) keys += row > at ? kDown : kUp;
        steps.push_back(std::move(keys));
        at = row;
    };
    if (isSeveral) {
        for (int choice = 0; choice < choices; ++choice) {
            if (picked.contains(choice) == ticked.contains(choice)) continue;
            go(choice);
            steps.push_back(isClaude ? "\r" : " ");
        }
    } else if (!picked.empty()) {
        go(*picked.begin());
        steps.push_back("\r");
        return steps;
    }
    if (words) {
        go(own);
        // Antigravity opens a field for them.
        if (agent == "agy") steps.push_back("\r");
        steps.push_back(*words);
    } else if (at == own && !isClaude) {
        // There, Return asks for words.
        go(0);
    }
    if (isSeveral && isClaude) go(next);
    steps.push_back("\r");
    return steps;
}

bool AskedQuestions::IsComplete(const std::string& screen) const {
    if (answered.size() == questions.size()) return true;
    std::vector<std::string> rows;
    for (const std::string& row : Split(screen, '\n')) rows.push_back(Bare(row));
    const auto line = std::find_if(rows.rbegin(), rows.rend(), IsLine);
    if (line == rows.rend()) return false;
    // In a narrow terminal the headers take several rows, up to "Submit".
    size_t ticks = 0;
    for (auto row = line.base(); row != rows.end(); ++row) {
        constexpr std::string_view kTick = "✔";
        for (size_t at = row->find(kTick); at != std::string::npos; at = row->find(kTick, at + kTick.size())) ++ticks;
        if (row->ends_with("Submit")) return ticks == questions.size();
    }
    return false;
}

AskedQuestions::Shown AskedQuestions::ShownOn(const std::string& screen, const std::optional<std::string>& agent) const {
    if (QuestionForm::AsksToSubmit(agent, screen)) return {Shown::Kind::Submit};
    if (QuestionForm::IsShown(Current(), agent, screen)) return {Shown::Kind::Question, index};
    for (size_t other = 0; other < questions.size(); ++other)
        if (other != index && QuestionForm::IsShown(questions[other], agent, screen)) return {Shown::Kind::Question, other};
    return {};
}

std::optional<AgentState> AskedQuestions::Keep(std::optional<AskedQuestions>& asked, std::optional<AgentState> state, const std::vector<AgentQuestion>& told) {
    if (!state || state->kind != AgentState::Kind::Asking) {
        // A permission of a subagent's may wait before them.
        if (!state || !state->IsWaiting()) asked.reset();
        return state;
    }
    const auto holds = [&state](const std::vector<AgentQuestion>& all) { return std::find(all.begin(), all.end(), state->question) != all.end(); };
    // Told twice, before and while it asks: the place in them stays.
    if (told.size() > 1 && holds(told) && (!asked || asked->questions != told)) asked = AskedQuestions{told};
    if (!asked || !holds(asked->questions)) {
        asked.reset();
        return state;
    }
    return AgentState::Asking(asked->Current());
}

}
