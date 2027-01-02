#include "Agents.h"

#include <algorithm>
#include <cmath>
#include <ctime>
#include <map>

#include "Text.h"

namespace agentterm {

namespace {

tm Local(double at) {
    const time_t moment = time_t(at);
    tm local{};
    localtime_s(&local, &moment);
    return local;
}

std::string Written(double at, const char* form) {
    const tm local = Local(at);
    char text[64];
    strftime(text, sizeof text, form, &local);
    return text;
}

bool IsSameDay(double a, double b) {
    const tm first = Local(a), second = Local(b);
    return first.tm_yday == second.tm_yday && first.tm_year == second.tm_year;
}

std::string Joined(const std::vector<std::string>& parts, const std::string& between) {
    std::string text;
    for (const std::string& part : parts) text += (text.empty() ? "" : between) + part;
    return text;
}

std::string Percent(double percent) { return std::to_string(int64_t(std::llround(std::clamp(percent, 0.0, 9999.0)))) + "%"; }

}

// ---- What it is doing

std::string AgentQuestion::Heading() const {
    std::vector<std::string> parts;
    if (number && of) parts.push_back("Question " + std::to_string(*number) + " of " + std::to_string(*of));
    if (TakesSeveral()) parts.push_back("Takes several answers");
    return Joined(parts, " · ");
}

std::string AgentQuestion::Headed() const {
    const std::string heading = Heading();
    return heading + (heading.empty() || text.empty() ? "" : "\n") + text;
}

AgentQuestion AgentQuestion::Plain() const {
    AgentQuestion plain;
    plain.text = text;
    plain.choices = choices;
    return plain;
}

std::string agent_stop::Name(const std::string& stop) {
    if (stop == kLimit) return "stopped: limit reached";
    if (stop == kSignIn) return "stopped: sign-in needed";
    if (stop == kInterrupted) return "interrupted";
    return "stopped by an error";
}

std::string AgentActivity::Words() const {
    static const std::map<std::string, std::string> kWords = {{kCommand, "running a command"}, {kEditing, "editing files"}, {kReading, "reading files"}, {kSearching, "searching"}, {kWeb, "using the web"}, {kCompacting, "compacting"}};
    std::vector<std::string> parts;
    if (const auto known = kind ? kWords.find(*kind) : kWords.end(); known != kWords.end()) parts.push_back(known->second);
    if (subagents && *subagents > 0) parts.push_back(*subagents == 1 ? "1 subagent" : std::to_string(*subagents) + " subagents");
    return Joined(parts, " · ");
}

AgentState AgentState::Plain() const {
    AgentState plain = *this;
    if (kind == Kind::Asking) plain.question = question.Plain();
    plain.stopped.reset();
    return plain;
}

AgentMark AgentState::Mark() const {
    switch (kind) {
    case Kind::Working: return AgentMark::Working;
    case Kind::Permission: return AgentMark::Permission;
    case Kind::Asking: return AgentMark::Asking;
    case Kind::Done: break;
    }
    return !stopped ? AgentMark::Done : IsInterrupted() ? AgentMark::Interrupted : AgentMark::Stopped;
}

std::string AgentState::Help() const {
    switch (kind) {
    case Kind::Working: return "Working since " + ClockTime(since);
    case Kind::Permission: return "Waiting for permission: " + question.text;
    case Kind::Asking: return "Waiting for an answer: " + question.text + (question.choices.empty() ? "" : "\n" + Joined(question.choices, " · "));
    case Kind::Done: return Capitalized(stopped ? agent_stop::Name(*stopped) : "done") + (said ? ": " + *said : "");
    }
    return {};
}

static void to_json(Json& json, const AgentQuestion& value) {
    json = {{"text", value.text}, {"choices", value.choices}};
    SetOptional(json, "number", value.number);
    SetOptional(json, "of", value.of);
    SetOptional(json, "several", value.several);
    SetOptional(json, "details", value.details);
}
static void from_json(const Json& json, AgentQuestion& value) {
    json.at("text").get_to(value.text);
    json.at("choices").get_to(value.choices);
    value.number = Optional<int>(json, "number");
    value.of = Optional<int>(json, "of");
    value.several = Optional<bool>(json, "several");
    value.details = Optional<std::vector<std::string>>(json, "details");
}

void to_json(Json& json, const AgentState& value) {
    json = Json::object();
    switch (value.kind) {
    case AgentState::Kind::Working: json["working"] = {{"since", value.since}}; break;
    case AgentState::Kind::Permission: json["waitingForPermission"] = {{"_0", value.question}}; break;
    case AgentState::Kind::Asking: json["waitingForAnswer"] = {{"_0", value.question}}; break;
    case AgentState::Kind::Done:
        json["done"] = Json::object();
        SetOptional(json["done"], "said", value.said);
        SetOptional(json["done"], "stopped", value.stopped);
        break;
    }
}

void from_json(const Json& json, AgentState& value) {
    if (const auto working = json.find("working"); working != json.end()) value = AgentState::Working(working->at("since"));
    else if (const auto permission = json.find("waitingForPermission"); permission != json.end()) value = AgentState::Permission(permission->at("_0").get<AgentQuestion>());
    else if (const auto asking = json.find("waitingForAnswer"); asking != json.end()) value = AgentState::Asking(asking->at("_0").get<AgentQuestion>());
    else value = AgentState::Done(Optional<std::string>(json.at("done"), "said"), Optional<std::string>(json.at("done"), "stopped"));
}

void to_json(Json& json, const AgentActivity& value) {
    json = Json::object();
    SetOptional(json, "kind", value.kind);
    SetOptional(json, "subagents", value.subagents);
}

void from_json(const Json& json, AgentActivity& value) {
    value.kind = Optional<std::string>(json, "kind");
    value.subagents = Optional<int>(json, "subagents");
}

// ---- What it has used

std::string UsageLimit::Label() const {
    if (windowMinutes == 10080) return "Week";
    if (windowMinutes > 0 && windowMinutes % 1440 == 0) return std::to_string(windowMinutes / 1440) + "d";
    if (windowMinutes > 0 && windowMinutes % 60 == 0) return std::to_string(windowMinutes / 60) + "h";
    return std::to_string(windowMinutes) + "m";
}

std::optional<double> SessionUsage::ContextFraction() const {
    if (!contextTokens || !contextWindow || *contextWindow <= 0) return std::nullopt;
    return std::min(1.0, double(*contextTokens) / double(*contextWindow));
}

std::string SessionUsage::ModelLine(const std::string& name) const { return model.value_or(name) + (effort ? " · " + *effort : ""); }

std::string ShortTokens(int64_t tokens) {
    char text[32];
    if (tokens >= 1'000'000) snprintf(text, sizeof text, "%.1fM", double(tokens) / 1e6);
    else if (tokens >= 10'000) snprintf(text, sizeof text, "%lldK", std::llround(double(tokens) / 1000));
    else if (tokens >= 1000) snprintf(text, sizeof text, "%.1fK", double(tokens) / 1000);
    else snprintf(text, sizeof text, "%lld", tokens);
    return text;
}

std::string AccountUsage::PercentText(const AccountLimit& limit) const { return showsRemaining ? Percent(limit.LeftPercent()) + " left" : Percent(limit.usedPercent) + " used"; }

std::string ShortReset(double at, double now) {
    const int64_t seconds = int64_t(at - now);
    if (seconds <= 0) return "now";
    if (seconds < 3600) return "in " + std::to_string(std::max<int64_t>(1, seconds / 60)) + "m";
    if (seconds < 24 * 3600) return "in " + std::to_string(seconds / 3600) + "h " + std::to_string(seconds % 3600 / 60) + "m";
    return Written(at, "%a ") + ClockTime(at);
}

std::string LongReset(double at, double now) {
    if (at <= now) return "Resetting now";
    return "Resets " + (IsSameDay(at, now) ? ClockTime(at) : Written(at, "%d %b at ") + ClockTime(at));
}

void to_json(Json& json, const UsageLimit& value) {
    json = {{"windowMinutes", value.windowMinutes}, {"usedPercent", value.usedPercent}};
    SetOptional(json, "resetsAt", value.resetsAt);
}
void from_json(const Json& json, UsageLimit& value) {
    json.at("windowMinutes").get_to(value.windowMinutes);
    json.at("usedPercent").get_to(value.usedPercent);
    value.resetsAt = Optional<double>(json, "resetsAt");
}

void to_json(Json& json, const SessionUsage& value) {
    json = {{"limits", value.limits}};
    SetOptional(json, "model", value.model);
    SetOptional(json, "contextTokens", value.contextTokens);
    SetOptional(json, "contextWindow", value.contextWindow);
    SetOptional(json, "premiumRequests", value.premiumRequests);
    SetOptional(json, "effort", value.effort);
}
void from_json(const Json& json, SessionUsage& value) {
    json.at("limits").get_to(value.limits);
    value.model = Optional<std::string>(json, "model");
    value.contextTokens = Optional<int64_t>(json, "contextTokens");
    value.contextWindow = Optional<int64_t>(json, "contextWindow");
    value.premiumRequests = Optional<double>(json, "premiumRequests");
    value.effort = Optional<std::string>(json, "effort");
}

static void to_json(Json& json, const AccountLimit& value) {
    json = {{"id", value.id}, {"title", value.title}, {"shortTitle", value.shortTitle}, {"usedPercent", value.usedPercent}};
    SetOptional(json, "resetsAt", value.resetsAt);
    SetOptional(json, "detail", value.detail);
}
static void from_json(const Json& json, AccountLimit& value) {
    json.at("id").get_to(value.id);
    json.at("title").get_to(value.title);
    json.at("shortTitle").get_to(value.shortTitle);
    json.at("usedPercent").get_to(value.usedPercent);
    value.resetsAt = Optional<double>(json, "resetsAt");
    value.detail = Optional<std::string>(json, "detail");
}
static void to_json(Json& json, const AccountUsageGroup& value) {
    json = {{"limits", value.limits}};
    SetOptional(json, "title", value.title);
    SetOptional(json, "note", value.note);
}
static void from_json(const Json& json, AccountUsageGroup& value) {
    json.at("limits").get_to(value.limits);
    value.title = Optional<std::string>(json, "title");
    value.note = Optional<std::string>(json, "note");
}
static void to_json(Json& json, const AccountUsageNote& value) { json = {{"label", value.label}, {"value", value.value}}; }
static void from_json(const Json& json, AccountUsageNote& value) {
    json.at("label").get_to(value.label);
    json.at("value").get_to(value.value);
}
void to_json(Json& json, const AccountUsage& value) {
    json = {{"agent", value.agent}, {"showsRemaining", value.showsRemaining}, {"groups", value.groups}, {"notes", value.notes}, {"fetchedAt", value.fetchedAt}};
    SetOptional(json, "plan", value.plan);
    SetOptional(json, "problem", value.problem);
}
void from_json(const Json& json, AccountUsage& value) {
    json.at("agent").get_to(value.agent);
    json.at("showsRemaining").get_to(value.showsRemaining);
    json.at("groups").get_to(value.groups);
    json.at("notes").get_to(value.notes);
    json.at("fetchedAt").get_to(value.fetchedAt);
    value.plan = Optional<std::string>(json, "plan");
    value.problem = Optional<std::string>(json, "problem");
}

// ---- Its hooks

std::string AgentLink::Summary() const { return !hooks ? "Waiting for the first hook" : *hooks ? "Hooks connected" : "No hook response"; }

void to_json(Json& json, const AgentLink& value) {
    json = Json::object();
    SetOptional(json, "hooks", value.hooks);
}
void from_json(const Json& json, AgentLink& value) { value.hooks = Optional<bool>(json, "hooks"); }

// ---- What it is told of

std::optional<AgentNotice> AgentNotice::Of(const Json& notice) {
    const Json& kind = notice.at("kind");
    const auto agent = kind.find("agent");
    const auto session = Optional<SessionId>(notice, "session");
    if (agent == kind.end() || !session) return std::nullopt;
    return AgentNotice{notice.at("id"), *session, notice.at("name"), notice.at("folder"), agent->at("_0").get<AgentState>()};
}

std::string AgentNotice::Why() const {
    switch (state.kind) {
    case AgentState::Kind::Done: return state.stopped ? agent_stop::Name(*state.stopped) : "is done";
    case AgentState::Kind::Permission: return "needs permission";
    case AgentState::Kind::Asking: return "asks a question";
    case AgentState::Kind::Working: return "is working";
    }
    return {};
}

std::string AgentNotice::Full() const {
    switch (state.kind) {
    case AgentState::Kind::Done: return state.said.value_or("");
    case AgentState::Kind::Permission: return state.question.text;
    case AgentState::Kind::Asking: return state.question.Headed() + (state.question.choices.empty() ? "" : "\n" + Joined(state.question.choices, " · "));
    case AgentState::Kind::Working: return {};
    }
    return {};
}

std::string AgentNotice::Detail() const {
    // An agent comes to the point at the end.
    constexpr size_t kLength = 300;
    return state.kind == AgentState::Kind::Done ? Suffix(Full(), kLength) : Full();
}

std::string AgentNotice::Words() const { return state.kind == AgentState::Kind::Asking ? state.question.Headed() : Detail(); }

void FloatingNotices::Show(const AgentNotice& notice, double now) {
    const std::optional<double> goes = notice.state.IsWaiting() ? std::nullopt : std::optional(now + stays_);
    for (Shown& one : shown_) {
        if (one.notice.id != notice.id) continue;
        one.notice = notice;
        if (!goes) one.goes.reset();
        else if (!one.goes && !one.isHovered) one.goes = goes;
        return;
    }
    // A session has one thing to say at a time.
    RemoveOf(notice.session);
    if (shown_.size() >= kMost) {
        const auto pushedOut = std::find_if(shown_.rbegin(), shown_.rend(), [](const Shown& one) { return !one.notice.state.IsWaiting(); });
        shown_.erase(pushedOut == shown_.rend() ? shown_.end() - 1 : std::next(pushedOut).base());
    }
    shown_.insert(shown_.begin(), {notice, goes});
}

void FloatingNotices::Remove(uint64_t id) {
    std::erase_if(shown_, [id](const Shown& one) { return one.notice.id == id; });
}

void FloatingNotices::RemoveOf(SessionId session) {
    std::erase_if(shown_, [session](const Shown& one) { return one.notice.session == session; });
}

void FloatingNotices::Hover(uint64_t id, bool isOver, double now) {
    for (Shown& one : shown_) {
        if (one.notice.id != id || one.isHovered == isOver) continue;
        one.isHovered = isOver;
        if (isOver) one.goes.reset();
        else if (!one.notice.state.IsWaiting()) one.goes = now + stays_;
    }
}

bool FloatingNotices::Expire(double now) {
    return std::erase_if(shown_, [now](const Shown& one) { return one.goes && *one.goes <= now; }) > 0;
}

// ---- Installing it, and its hooks

std::optional<InstallGuide> InstallGuide::For(const std::string& agent, const std::string& name, bool isWindows) {
    const auto either = [isWindows](const char* windows, const char* mac) { return std::string(isWindows ? windows : mac); };
    if (agent == "claude")
        return InstallGuide{agent, name, either("irm https://claude.ai/install.ps1 | iex", "curl -fsSL https://claude.ai/install.sh | bash"), either("winget install Anthropic.ClaudeCode", "brew install --cask claude-code"),
            "https://code.claude.com/docs/en/setup", "A Claude Pro, Max, Ultra, Team or Enterprise plan, or a Console account."};
    if (agent == "codex")
        return InstallGuide{agent, name, either("irm https://chatgpt.com/codex/install.ps1 | iex", "curl -fsSL https://chatgpt.com/codex/install.sh | sh"), either("winget install OpenAI.Codex", "brew install --cask codex"),
            "https://github.com/openai/codex", std::nullopt};
    if (agent == "agy")
        return InstallGuide{agent, name, either("irm https://antigravity.google/cli/install.ps1 | iex", "curl -fsSL https://antigravity.google/cli/install.sh | bash"),
            isWindows ? std::optional<std::string>("winget install Google.AntigravityCLI") : std::nullopt, "https://antigravity.google/docs/getting-started?tab=cli", std::nullopt};
    if (agent == "copilot")
        return InstallGuide{agent, name, either("winget install GitHub.Copilot", "curl -fsSL https://gh.io/copilot-install | bash"), isWindows ? std::nullopt : std::optional<std::string>("brew install --cask copilot-cli"),
            "https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli", "An active GitHub Copilot subscription."};
    return std::nullopt;
}

bool AgentSetupReport::NeedsSetup() const {
    return std::any_of(agents.begin(), agents.end(), [](const AgentSetupState& one) { return one.isInstalled && !one.steps.empty() && !one.IsSetUp(); });
}

static void to_json(Json& json, const AgentSetupStep& value) { json = {{"title", value.title}, {"command", value.command}}; }
static void from_json(const Json& json, AgentSetupStep& value) {
    json.at("title").get_to(value.title);
    json.at("command").get_to(value.command);
}
static void to_json(Json& json, const AgentSetupState& value) {
    json = {{"agent", value.agent}, {"name", value.name}, {"installed", value.isInstalled}, {"steps", value.steps}, {"removeSteps", value.removeSteps}};
    SetOptional(json, "hooks", value.hooks);
    SetOptional(json, "oldServer", value.oldServer);
    SetOptional(json, "statusLine", value.statusLine);
    SetOptional(json, "sharedServerOff", value.sharedServerOff);
    SetOptional(json, "note", value.note);
    SetOptional(json, "problem", value.problem);
}
static void from_json(const Json& json, AgentSetupState& value) {
    json.at("agent").get_to(value.agent);
    json.at("name").get_to(value.name);
    json.at("installed").get_to(value.isInstalled);
    json.at("steps").get_to(value.steps);
    json.at("removeSteps").get_to(value.removeSteps);
    value.hooks = Optional<bool>(json, "hooks");
    value.oldServer = Optional<bool>(json, "oldServer");
    value.statusLine = Optional<bool>(json, "statusLine");
    value.sharedServerOff = Optional<bool>(json, "sharedServerOff");
    value.note = Optional<std::string>(json, "note");
    value.problem = Optional<std::string>(json, "problem");
}
void to_json(Json& json, const AgentSetupReport& value) { json = {{"agents", value.agents}, {"busy", value.busy}}; }
void from_json(const Json& json, AgentSetupReport& value) {
    json.at("agents").get_to(value.agents);
    json.at("busy").get_to(value.busy);
}

}
