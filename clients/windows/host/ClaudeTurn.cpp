#include "ClaudeTurn.h"

#include <algorithm>
#include <string_view>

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

/// The tasks a prompt of Claude Code's own says are over; nothing for a prompt of the user's.
std::optional<std::set<std::string>> EndedIn(const std::string& prompt) {
    if (!prompt.starts_with("<task-notification>")) return std::nullopt;
    constexpr std::string_view kTag = "<task-id>";
    std::set<std::string> ended;
    for (size_t at = prompt.find(kTag); at != std::string::npos; at = prompt.find(kTag, at)) {
        at += kTag.size();
        ended.insert(prompt.substr(at, prompt.find('<', at) - at));
    }
    return ended;
}

}

Change ClaudeTurn::ChangeOf(const std::string& event, const Json& input, const std::optional<AgentState>& state, double at) {
    Change change = hooks::ChangeOf("claude", event, input, at);
    if (!change.isNew || !change.state) return change;
    // Interrupted, say: what waited does no more.
    if (!state || !state->IsWaiting()) waits_.clear();
    const auto agent = TextIn(input, "agent_id");
    if (event == "UserPromptSubmit") {
        // One of its own says that something ended, not that the user went on.
        if (const auto ended = EndedIn(TextIn(input, "prompt").value_or("")))
            return Settle(change, [&](const auto& waiting) { return waiting && ended->contains(*waiting); });
        leftRunning_ = running_;
        waits_.clear();
        return change;
    }
    // Ended, and nothing of it asks any more.
    if (change.state->stopped) {
        waits_.clear();
        return change;
    }
    if (change.state->IsWaiting()) {
        std::erase_if(waits_, [&](const Wait& wait) { return wait.agent == agent; });
        waits_.push_back({agent, *change.state});
        return change;
    }
    if (event == "Stop") {
        running_.clear();
        std::set<std::string> agents;
        if (const auto tasks = input.find("background_tasks"); tasks != input.end() && tasks->is_array())
            for (const Json& task : *tasks)
                if (const auto id = TextIn(task, "id")) (IsAgent(task) ? agents : running_).insert(*id);
        const bool isOver = agents.empty() && std::includes(leftRunning_.begin(), leftRunning_.end(), running_.begin(), running_.end());
        return Settle(isOver ? change : Change{true, AgentState::Working(at)}, [&](const auto& waiting) { return !waiting || !agents.contains(*waiting); });
    }
    const auto answer = input.is_object() ? input.find("tool_response") : input.end();
    const auto ofAnswer = [&](const char* key) { return answer != input.end() ? TextIn(*answer, key) : std::nullopt; };
    if (const auto started = ofAnswer("backgroundTaskId")) running_.insert(*started);
    // While one waits, what another does says nothing of it. A subagent the main conversation waited
    // for is over once its tool is.
    const auto ended = ofAnswer("agentId");
    return Settle(change, [&](const auto& waiting) { return waiting == agent || (waiting && waiting == ended); });
}

Change ClaudeTurn::Settle(const Change& change, const std::function<bool(const std::optional<std::string>&)>& isOver) {
    const bool isShownOver = waits_.empty() || isOver(waits_.back().agent);
    std::erase_if(waits_, [&](const Wait& wait) { return isOver(wait.agent); });
    if (waits_.empty()) return change;
    return isShownOver ? Change{true, waits_.back().state} : Change{};
}

}
