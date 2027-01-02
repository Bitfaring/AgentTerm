#include "AgentWork.h"

#include <map>

#include "Text.h"

namespace agentterm::hooks {

namespace {

/// A text Copilot CLI has under a name of its own. What is in another form than it was says nothing.
std::optional<std::string> TextIn(const Json& input, const char* name, const char* copilots) {
    if (!input.is_object()) return std::nullopt;
    for (const char* key : {name, copilots})
        if (const auto found = input.find(key); found != input.end()) return found->is_string() ? std::optional(found->get<std::string>()) : std::nullopt;
    return std::nullopt;
}

std::optional<std::string> KindOf(const std::optional<std::string>& tool) {
    static const std::map<std::string, const char*> kKinds = {
        {"bash", AgentActivity::kCommand}, {"powershell", AgentActivity::kCommand},
        {"edit", AgentActivity::kEditing}, {"write", AgentActivity::kEditing}, {"notebookedit", AgentActivity::kEditing}, {"create", AgentActivity::kEditing}, {"apply_patch", AgentActivity::kEditing},
        {"read", AgentActivity::kReading}, {"view", AgentActivity::kReading},
        {"grep", AgentActivity::kSearching}, {"glob", AgentActivity::kSearching}, {"rg", AgentActivity::kSearching},
        {"webfetch", AgentActivity::kWeb}, {"websearch", AgentActivity::kWeb}, {"web_fetch", AgentActivity::kWeb}, {"web_search", AgentActivity::kWeb},
    };
    const auto found = tool ? kKinds.find(ToLower(*tool)) : kKinds.end();
    return found == kKinds.end() ? std::nullopt : std::optional<std::string>(found->second);
}

}

std::optional<AgentActivity> AgentWork::ActivityIn(const std::optional<AgentState>& state) const {
    const AgentActivity activity{kind_, subagents_.empty() ? std::nullopt : std::optional(int(subagents_.size()))};
    // Asked to compact, it is done with its turn all the while.
    if (activity.IsCompacting() && !(state && state->IsWaiting())) return activity;
    if (!state || state->kind != AgentState::Kind::Working || activity == AgentActivity{}) return std::nullopt;
    return activity;
}

bool AgentWork::StopCompacting() {
    if (kind_ != AgentActivity::kCompacting) return false;
    kind_.reset();
    return true;
}

void AgentWork::Take(const std::string& agent, const std::string& event, const Json& input) {
    // Copilot CLI has names of its own for the same events.
    const std::string name = Capitalized(event);
    if (const auto subagent = TextIn(input, "agent_id", "agentId")) {
        const std::string type = TextIn(input, "agent_type", "agentType").value_or("");
        // By any event of its own, should its start have been missed. Claude Code's helpers of its own
        // have no type.
        if (name == "SubagentStop") subagents_.erase(*subagent);
        else if (!type.empty() && name != "AgentStop") subagents_.insert(*subagent);
        return;
    }
    if (name == "PreToolUse") {
        kind_ = KindOf(TextIn(input, "tool_name", "toolName"));
    } else if (name == "PostToolUse" || name == "PostToolUseFailure") {
        // What takes long is over when it is over. A file is read in no time: that is what it is at until
        // it does something else.
        if (kind_ == AgentActivity::kCommand || kind_ == AgentActivity::kWeb) kind_.reset();
    } else if (name == "PreCompact") {
        // Copilot CLI does not say when it has: asked to by the user, nothing would come after it.
        if (agent != "copilot" || TextIn(input, "trigger", "trigger") == "auto") kind_ = AgentActivity::kCompacting;
    } else if (name == "Stop" || name == "AgentStop") {
        kind_.reset();
        // Claude Code names those that go on.
        const auto tasks = input.is_object() ? input.find("background_tasks") : input.end();
        if (tasks == input.end() || !tasks->is_array()) return;
        std::set<std::string> goOn;
        for (const Json& task : *tasks)
            if (const auto id = TextIn(task, "id", "id")) goOn.insert(*id);
        std::erase_if(subagents_, [&](const std::string& one) { return !goOn.contains(one); });
    } else if (name == "Interrupt" || name == "StopFailure") {
        *this = AgentWork();
    } else if (name == "PostCompact" || name == "UserPromptSubmit" || name == "UserPromptSubmitted") {
        kind_.reset();
    }
}

}
