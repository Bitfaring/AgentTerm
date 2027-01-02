#pragma once
#include <optional>
#include <string>
#include <vector>

#include "Agents.h"

namespace agentterm {

/// The two choices of a command an agent asks leave to run, where all of it can be read where it is
/// told. As clients/Sources/AgentTermProtocol/Agents/PermissionChoice.swift.
namespace permission {

inline constexpr const char* kAllow = "Allow";
inline constexpr const char* kDeny = "Deny";
inline constexpr const char* kNotShown = "The agent's terminal does not show that question now, so nothing was sent. Open the session to answer it.";

/// What an agent asks to run, and why when it says so.
AgentQuestion Question(const std::string& command, const std::string& reason = {});
/// The command such a question is about.
std::string CommandOf(const AgentQuestion& question);
/// `kAllow` or `kDeny`, when `text` is one and the state offers them.
std::optional<std::string> Picked(const std::string& text, const AgentState& state);

}

/// How an answer given away from the session is typed into the agent's terminal. As
/// clients/Sources/AgentTermHost/Agents/AgentAnswer.swift, where what each agent's list takes was tried.
namespace answer {

/// What to type, in steps a moment apart: an agent takes text that arrives with its Return as pasted.
/// `picked`: the choices, for a question that takes several; `text` is then what the user adds of their
/// own, or empty. `screen`: what the agent's terminal shows now, which the keys go from.
///
/// Nothing when it is not to be typed: the question is one of several, or takes several choices, and
/// the terminal does not show it.
std::optional<std::vector<std::string>> Steps(const std::optional<std::string>& agent, const AgentState& state, const std::string& text, bool takesPaste, const std::vector<std::string>& picked = {},
    const std::string& screen = {});

/// Whether the agent's terminal shows, now, its question for leave to run this command, with "Yes"
/// marked. Without this, Allow could allow another command, or send what is being written.
bool IsShown(const AgentQuestion& question, const std::optional<std::string>& agent, const std::string& screen);

}

}
