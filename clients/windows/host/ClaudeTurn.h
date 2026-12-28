#pragma once
#include <optional>
#include <set>
#include <string>

#include "AgentHooks.h"

namespace agentterm::hooks {

/// What Claude Code has under way beside its main conversation, kept by the host from one of its
/// hooks to the next. As clients/Sources/AgentTermHost/Agents/ClaudeTurn.swift.
///
/// It ends its turn (`Stop`) while a subagent or a command of that turn still runs in the background,
/// names them, and goes on by itself when one ends: a prompt of its own, a `<task-notification>`,
/// comes in. Until the last of them is over the session works.
class ClaudeTurn {
public:
    /// The state an event puts the session in, given the one it is in.
    Change ChangeOf(const std::string& event, const Json& input, const std::optional<AgentState>& state, double at);

private:
    /// What the last `Stop` said still runs.
    std::set<std::string> running_;
    /// What ran already when the user last sent a prompt, but for the agents: a server left running,
    /// say, which the turns after it do not wait for.
    std::set<std::string> leftRunning_;
    /// The subagent that waits for the user; nothing: the main conversation, if any.
    std::optional<std::string> asking_;
};

}
