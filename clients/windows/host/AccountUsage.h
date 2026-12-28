#pragma once
#include <windows.h>

#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "Agents.h"
#include "Http.h"
#include "Json.h"
#include "Loop.h"

namespace agentterm {

/// Asks each agent's service what the signed-in account has used and has left: the figures `/usage`
/// shows in Claude Code and `/status` in Codex. As clients/Sources/AgentTermHost/Agents/AccountUsageFetcher.swift.
///
/// The services want the agent's own sign-in. It is read where the agent keeps it on this PC, used
/// for the one request, and not kept. It is sent only to the service that issued it, over HTTPS, and
/// never refreshed or written back: renewing it is the agent's business, and doing it here could sign
/// the agent out. Nothing of it is logged or sent to a client.
namespace account_usage {

/// The world outside, so that a test can stand in for it.
struct World {
    /// What Windows' Credential Manager keeps under a name.
    std::function<std::optional<std::string>(const std::string& name)> credential;
    std::function<std::optional<std::string>(const std::string& path)> file;
    /// What a program of the user's says.
    std::function<std::optional<std::string>(const std::string& program, const std::vector<std::string>& arguments)> run;
    std::function<HttpAnswer(const HttpRequest&)> http;
    std::function<std::optional<std::string>(const std::string& name)> variable;
    /// The agents' own folders.
    std::string claude, codex, gemini;
    std::function<double()> now;

    /// This PC's. Nothing for a test's or a trial's host, whose sessions are not of the user's
    /// accounts: it asks no service, but a stand-in on this PC that AGENTTERM_ACCOUNT_SERVICE names.
    static std::optional<World> OfThisPc(HttpClient& http, HANDLE stopping);
};

/// Nothing for what is no agent.
std::optional<AccountUsage> Fetch(const std::string& agent, const World& world);

std::optional<std::string> ClaudePlan(const std::optional<std::string>& subscription, const std::optional<std::string>& tier);
AccountUsage ParseClaude(const Json& body, double now);
AccountUsage ParseCodex(const Json& body, double now);
AccountUsage ParseCopilot(const Json& body, double now);
AccountUsage ParseAntigravity(const Json& body, double now);

}

/// What each agent's account has used and has left, as its service last said. Used on the host's
/// loop; the services are asked off it. As clients/Sources/AgentTermHost/Agents/AccountUsageKeeper.swift.
class AccountUsageKeeper {
public:
    using Fetch = std::function<std::optional<AccountUsage>(const std::string& agent)>;
    /// How old an answer may get while its agent has a session, and before it is asked for again by hand.
    static constexpr double kInterval = 300, kAgain = 15;

    /// `changed` is called when a service said something else than before. With no `fetch` nothing is asked.
    AccountUsageKeeper(Loop& loop, Loop& asking, Fetch fetch, std::function<void()> changed);

    /// Asks the services of these agents whose last answer is older than `age` seconds.
    void Refresh(const std::set<std::string>& agents, double age = kInterval);
    std::vector<AccountUsage> List() const;

private:
    void Answered(const std::string& agent, std::optional<AccountUsage> answer);

    Loop& loop_;
    Loop& asking_;
    const Fetch fetch_;
    const std::function<void()> changed_;
    std::map<std::string, AccountUsage> usage_;
    std::map<std::string, double> askedAt_;
    std::set<std::string> isAsking_;
};

}
