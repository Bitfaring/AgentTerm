#pragma once
#include <filesystem>
#include <optional>
#include <string>
#include <vector>

#include "Agents.h"
#include "Bytes.h"
#include "Json.h"

/// How the host learns what the agent in a session is doing: from the agent itself, through its
/// hooks, never from what is on the screen. As clients/Sources/AgentTermHost/Agents/AgentHooks.swift.
///
/// An agent is given nothing on its command line: the hooks are in its own configuration, where the
/// user had them put (`AgentSetup`), and run in every session of that agent. Each runs
/// `agenttermd-cli hook <agent> <event>`, which saves what it is told in the file the session's
/// environment names (`channel::kEventsVariable`), and does nothing outside this build's sessions.
namespace agentterm::hooks {

/// The events this build asks of an agent; none of one it gives no hooks.
const std::vector<std::string>& Events(const std::string& agent);

/// Where a record, and what is read of it, holds the order of the questions of Copilot CLI's form.
inline constexpr const char* kFormOrder = "order";

/// Saves what a hook was told, for the host: the latest event only, since the state follows from it.
bool Save(std::string_view input, const std::string& agent, const std::string& event, const std::filesystem::path& file);

struct Change {
    /// False when the event says nothing new.
    bool isNew = false;
    /// Nothing: not known.
    std::optional<AgentState> state;
};
/// The state an event puts a session in, from what each agent was seen to tell its hooks.
Change ChangeOf(const std::string& agent, const std::string& event, const Json& input, double at);

/// Every question an event asks, in order: one after another in the agent's terminal, which no hook
/// tells. None when it asks none.
std::vector<AgentQuestion> Questions(const std::string& agent, const std::string& event, const Json& input);

/// What is said of a session whose agent's state cannot all be known, before it said anything and after.
std::optional<std::string> Note(const std::optional<std::string>& agent, bool isBeforeAnyEvent);

/// Input that may have stopped a turn: Escape alone, or Control C. After it the state is not known
/// until the agent says more.
bool MayStopATurn(ByteView input);

/// Sees when a first message was sent to an agent, from what is typed into its session. As
/// clients/Sources/AgentTermHost/Agents/FirstPromptInput.swift.
class FirstPrompt {
public:
    /// Whether this sends one.
    bool Submits(ByteView input);

private:
    int characters_ = 0;
    bool isEscaped_ = false, isPasting_ = false;
    std::optional<std::string> sequence_;
};

/// What a hook prints back to its agent. Antigravity asks every `PreToolUse` hook for a decision;
/// "allow" leaves it to its own rules, which ask the user as they would without the hook. The others
/// need nothing.
std::string Reply(const std::string& agent, const std::string& event);

}
