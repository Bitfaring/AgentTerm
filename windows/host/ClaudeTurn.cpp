#include "ClaudeTurn.h"

#include <algorithm>

namespace agentterm::hooks {

namespace {

std::optional<std::string> TextIn(const Json& json, const char* key) {
    if (!json.is_object()) return std::nullopt;
    const auto found = json.find(key);
    return found != json.end() && found->is_string() ? std::optional(found->get<std::string>()) : std::nullopt;
}

/// Whether a task is one that thinks, whose end always wakes the turn.
bool IsAgent(const Json& task) {
    const auto type = TextIn(task, "type");
    return type == "subagent" || type == "workflow";
}

}

Change ClaudeTurn::ChangeOf(const std::string& event, const Json& input, const std::optional<AgentState>& state, double at) {
    Change change = hooks::ChangeOf("claude", event, input, at);
    if (!change.isNew || !change.state) return change;
    if (event == "UserPromptSubmit") {
        // One of its own says that something ended, not that the user went on.
        if (!TextIn(input, "prompt").value_or("").starts_with("<task-notification>")) leftRunning_ = running_;
        return change;
    }
    if (change.state->IsWaiting()) {
        asking_ = TextIn(input, "agent_id");
        return change;
    }
    const bool isAsking = state && state->IsWaiting();
    if (event == "Stop") {
        running_.clear();
        std::set<std::string> agents;
        if (const auto tasks = input.find("background_tasks"); tasks != input.end() && tasks->is_array())
            for (const Json& task : *tasks)
                if (const auto id = TextIn(task, "id")) (IsAgent(task) ? agents : running_).insert(*id);
        if (isAsking && asking_ && agents.contains(*asking_)) return {};
        if (agents.empty() && std::includes(leftRunning_.begin(), leftRunning_.end(), running_.begin(), running_.end())) return change;
        return {true, AgentState::Working(at)};
    }
    // While one waits, what another does says nothing of it. A subagent the main conversation waited
    // for is over once its tool is.
    const auto answer = input.is_object() ? input.find("tool_response") : input.end();
    const auto ended = answer != input.end() ? TextIn(*answer, "agentId") : std::nullopt;
    if (isAsking && asking_ != TextIn(input, "agent_id") && (!asking_ || asking_ != ended)) return {};
    return change;
}

}
