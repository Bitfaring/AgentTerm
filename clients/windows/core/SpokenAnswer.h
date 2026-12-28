#pragma once
#include <optional>
#include <string>
#include <vector>

#include "Agents.h"

namespace agentterm {

/// What of an agent's answer is read aloud. Agents write Markdown, meant to be looked at: its marks
/// are not said, and code, which nobody can follow by ear, is left out. As the other apps' `SpokenAnswer`.
std::vector<std::string> SpokenParagraphs(const std::string& answer);

/// Why there is no answer to read of the session in front, for who pressed the speaker, and what to
/// do. `agent` is the name of the agent in it, empty for a shell.
std::string WhyNothingToRead(const std::string& agent, const std::optional<AgentState>& state, const std::optional<AgentLink>& link);

}
