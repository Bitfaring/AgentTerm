#pragma once
#include <filesystem>
#include <optional>
#include <string>

#include "Agents.h"

/// Lets AgentTerm see what Claude Code tells its status line, which it writes nowhere: how full the
/// context is and the account's limits. `agenttermd-cli statusline` is that status line: it saves
/// what it is given for the host, and then runs the one the user had. As
/// clients/Sources/AgentTermHost/Agents/StatusLineRelay.swift.
namespace agentterm::status_line {

/// Saves the input in `file`, the session's, and returns what the user's own status line prints for
/// it. Without a file, outside a session of this build's, nothing is saved.
std::string Relay(const std::string& input, const std::optional<std::filesystem::path>& file);

/// The status line of before, kept while AgentTerm's has its place.
std::filesystem::path PreviousFile();
/// Whether a command is AgentTerm's, of any build.
bool IsAgentTerms(const std::string& command);
/// Where the relay says why it could not save what it was given. Gone once it saves again.
std::filesystem::path FailureFile(const std::filesystem::path& file);
/// What Claude Code told the status line, as usage.
std::optional<SessionUsage> UsageIn(const std::string& input);

/// The Bash that Claude Code runs commands in, when there is one. Without it, it runs them in PowerShell.
std::optional<std::wstring> GitBash();

}
