#pragma once
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "Agents.h"

namespace agentterm {

/// The form an agent asks its questions with, as its terminal shows it now: which row is marked and
/// which choices are ticked. What is typed to answer goes from there, as someone may have moved in it,
/// and Copilot CLI marks the choice its agent proposes, not the first. As
/// clients/Sources/AgentTermHost/Agents/QuestionForm.swift, where what each agent draws was tried.
struct QuestionForm {
    /// Which choices are ticked, where it takes several.
    std::set<int> ticked;
    /// The marked row: a choice by its number, then the row for the user's own words, then Claude
    /// Code's "Next" or "Submit".
    int marked = 0;
    int choices = 0;
    /// Words of the user's own are in it already, typed in the terminal.
    bool hasOwnWords = false;
    bool operator==(const QuestionForm&) const = default;

    /// The form of this question, when the terminal shows it; nothing for another, and for what is not
    /// recognized.
    static std::optional<QuestionForm> Read(const AgentQuestion& question, const std::optional<std::string>& agent, const std::string& screen);
    /// Whether the terminal shows this question of a form: one with no choices, which takes words
    /// alone, too.
    static bool IsShown(const AgentQuestion& question, const std::optional<std::string>& agent, const std::string& screen);
    /// Whether Claude Code shows the answers to several questions together, with "Submit answers"
    /// marked, which takes one more Return.
    static bool AsksToSubmit(const std::optional<std::string>& agent, const std::string& screen);

    /// What to type to answer with these choices, and with words of the user's own when there are any.
    std::vector<std::string> Steps(const std::set<int>& picked, const std::optional<std::string>& words, bool isSeveral, const std::string& agent) const;
};

/// The questions an agent asked together, and which of them it is at. Its hooks tell of them once, all
/// at once: which one is shown is read off its terminal, whoever answered the one before.
struct AskedQuestions {
    std::vector<AgentQuestion> questions;
    size_t index = 0;
    /// The last was answered from a device: what the agent shows after it, to submit them all, is taken
    /// for the user.
    bool isToBeSubmitted = false;
    /// Those answered from a device.
    std::set<size_t> answered;
    bool operator==(const AskedQuestions&) const = default;

    const AgentQuestion& Current() const { return questions[index]; }
    bool IsAtLast() const { return index + 1 == questions.size(); }
    /// Whether none was passed over: answered from a device, or ticked in the line of their headers.
    bool IsComplete(const std::string& screen) const;

    /// What the terminal shows now.
    struct Shown {
        enum class Kind { Nothing, Question, Submit } kind = Kind::Nothing;
        size_t index = 0;
        bool operator==(const Shown&) const = default;
    };
    /// The one it was at first, then the others.
    Shown ShownOn(const std::string& screen, const std::optional<std::string>& agent) const;

    /// The state an event put a session in, with the questions it told of: several are kept in
    /// `asked` while one of them waits, and the state is then the one the terminal is at.
    static std::optional<AgentState> Keep(std::optional<AskedQuestions>& asked, std::optional<AgentState> state, const std::vector<AgentQuestion>& told);
};

}
