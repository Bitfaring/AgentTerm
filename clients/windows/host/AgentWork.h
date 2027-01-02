#pragma once
#include <optional>
#include <set>
#include <string>

#include "Agents.h"
#include "Json.h"

namespace agentterm::hooks {

/// What a session's agent is at while it works, kept from one of its hooks to the next: the kind of tool
/// its main conversation uses, compacting, and the subagents beside it. As
/// clients/Sources/AgentTermHost/Agents/AgentWork.swift, where what each agent tells was recorded;
/// Antigravity tells nothing of it that lasts.
class AgentWork {
public:
    void Take(const std::string& agent, const std::string& event, const Json& input);
    /// Escape was typed, which ends the compacting the user asked for: no hook says so. Whether it was
    /// compacting.
    bool StopCompacting();
    /// What is told of it, in the state the session is in.
    std::optional<AgentActivity> ActivityIn(const std::optional<AgentState>& state) const;

private:
    std::optional<std::string> kind_;
    std::set<std::string> subagents_;
};

}
