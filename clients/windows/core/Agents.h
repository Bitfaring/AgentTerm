#pragma once
#include <optional>
#include <string>
#include <vector>

#include "Bytes.h"
#include "Frame.h"
#include "Json.h"

// What an agent does and has used, as clients/Sources/AgentTermProtocol has it, and what the apps say of it.

namespace agentterm {

/// What an agent asks, in its own words.
struct AgentQuestion {
    std::string text;
    /// Empty when the agent does not say which it offers.
    std::vector<std::string> choices;
    /// Which it is of those the agent asks together, from 1, and how many they are: they are asked one
    /// after another, and the answer to the last submits them all. Nothing for one asked alone.
    std::optional<int> number, of;
    /// It takes several of its choices. Nothing when it takes one.
    std::optional<bool> several;
    /// What the agent says more of each choice, in their order, empty where it says nothing. Nothing
    /// when it says nothing of any.
    std::optional<std::vector<std::string>> details;

    bool TakesSeveral() const { return several == true; }
    /// "Question 2 of 3", "Takes several answers"; empty for one that is asked alone and takes one.
    std::string Heading() const;
    /// The question under its heading.
    std::string Headed() const;
    /// As an app from before 2.0 knows it: its text and its choices.
    AgentQuestion Plain() const;
    bool operator==(const AgentQuestion&) const = default;
};

/// Why a turn ended before the agent was done with it. Open: one this build does not know is an error.
namespace agent_stop {
/// The plan's limit, or the credit, is used up.
inline constexpr const char* kLimit = "limit";
inline constexpr const char* kSignIn = "signIn";
/// The agent's service, or what was asked of it, failed.
inline constexpr const char* kError = "error";
/// The user stopped it: nothing to tell them of.
inline constexpr const char* kInterrupted = "interrupted";
/// As a state's name: "stopped: sign-in needed".
std::string Name(const std::string& stop);
}

/// The mark of what an agent does, the same in every app.
enum class AgentMark : uint8_t { Working, Permission, Asking, Done, Stopped, Interrupted };

/// What an agent that works is at, and who works beside it, as its hooks tell: beside `AgentState`, which
/// says all that a device acts on. Never a command or the name of a file: it is shown where others can
/// look. As clients/Sources/AgentTermProtocol/Agents/AgentActivity.swift.
struct AgentActivity {
    /// Open: one this build does not know says nothing here.
    static constexpr const char* kCommand = "command";
    static constexpr const char* kEditing = "editing";
    static constexpr const char* kReading = "reading";
    static constexpr const char* kSearching = "searching";
    static constexpr const char* kWeb = "web";
    /// It makes its conversation shorter, by itself or asked to.
    static constexpr const char* kCompacting = "compacting";

    std::optional<std::string> kind;
    /// How many subagents work for it; nothing for none.
    std::optional<int> subagents;

    bool IsCompacting() const { return kind == kCompacting; }
    /// "running a command · 2 subagents"; empty when it says nothing.
    std::string Words() const;
    bool operator==(const AgentActivity&) const = default;
};
void to_json(Json& json, const AgentActivity& value);
void from_json(const Json& json, AgentActivity& value);

/// What the agent in a session is doing, as it says it itself through its hooks.
struct AgentState {
    enum class Kind : uint8_t { Working, Permission, Asking, Done };
    Kind kind = Kind::Working;
    double since = 0;
    AgentQuestion question;
    std::optional<std::string> said;
    /// Why its turn ended early, when it did (`agent_stop`), which an app from before 2.0 takes for done.
    std::optional<std::string> stopped;

    static AgentState Working(double since) { return {.kind = Kind::Working, .since = since}; }
    static AgentState Permission(AgentQuestion question) { return {.kind = Kind::Permission, .question = std::move(question)}; }
    static AgentState Asking(AgentQuestion question) { return {.kind = Kind::Asking, .question = std::move(question)}; }
    static AgentState Done(std::optional<std::string> said, std::optional<std::string> stopped = std::nullopt) { return {.kind = Kind::Done, .said = std::move(said), .stopped = std::move(stopped)}; }

    bool IsWaiting() const { return kind == Kind::Permission || kind == Kind::Asking; }
    bool IsInterrupted() const { return stopped == agent_stop::kInterrupted; }
    AgentMark Mark() const;
    /// What it said at the end of its turn, when it is done with it and told it; else empty.
    std::string Answer() const { return kind == Kind::Done && !stopped ? said.value_or("") : std::string(); }
    /// "Working since 14:02", "Waiting for permission: …", for the tip of its mark.
    std::string Help() const;
    /// As an app from before 2.0 knows it.
    AgentState Plain() const;
    /// Whether `other`, the state a device answers, is this one: as an earlier app says it, too.
    bool IsNamedBy(const AgentState& other) const { return other == *this || other == Plain(); }
    bool operator==(const AgentState&) const = default;
};
void to_json(Json& json, const AgentState& value);
void from_json(const Json& json, AgentState& value);

struct UsageLimit {
    int windowMinutes = 0;
    double usedPercent = 0;
    std::optional<double> resetsAt;
    /// "5h", "Week", "3d".
    std::string Label() const;
    bool operator==(const UsageLimit&) const = default;
};
void to_json(Json& json, const UsageLimit& value);
void from_json(const Json& json, UsageLimit& value);

/// What an agent's session has used, from the agent's own records of the conversation.
struct SessionUsage {
    std::optional<std::string> model;
    std::optional<int64_t> contextTokens, contextWindow;
    std::vector<UsageLimit> limits;
    std::optional<double> premiumRequests;
    std::optional<std::string> effort;

    bool IsEmpty() const { return !model && !contextTokens && limits.empty() && !premiumRequests && !effort; }
    /// From 0 to 1, when the window is known.
    std::optional<double> ContextFraction() const;
    /// The model, with how hard it thinks when that is known.
    std::string ModelLine(const std::string& name) const;
    bool operator==(const SessionUsage&) const = default;
};
void to_json(Json& json, const SessionUsage& value);
void from_json(const Json& json, SessionUsage& value);
/// "236K", "1.2M", "850".
std::string ShortTokens(int64_t tokens);

struct AccountLimit {
    std::string id, title, shortTitle;
    double usedPercent = 0;
    std::optional<double> resetsAt;
    std::optional<std::string> detail;
    double LeftPercent() const { return usedPercent > 100 ? 0 : 100 - usedPercent; }
    bool operator==(const AccountLimit&) const = default;
};
struct AccountUsageGroup {
    std::optional<std::string> title, note;
    std::vector<AccountLimit> limits;
    bool operator==(const AccountUsageGroup&) const = default;
};
struct AccountUsageNote {
    std::string label, value;
    bool operator==(const AccountUsageNote&) const = default;
};
/// What an agent's account has used and has left, as its service reports it.
struct AccountUsage {
    std::string agent;
    std::optional<std::string> plan;
    /// Whether the agent itself speaks of what is left rather than of what is used.
    bool showsRemaining = true;
    std::vector<AccountUsageGroup> groups;
    std::vector<AccountUsageNote> notes;
    double fetchedAt = 0;
    std::optional<std::string> problem;
    /// "55% used" or "45% left".
    std::string PercentText(const AccountLimit& limit) const;
    bool operator==(const AccountUsage&) const = default;
};
void to_json(Json& json, const AccountUsage& value);
void from_json(const Json& json, AccountUsage& value);

/// "in 2h 10m" for today, "Fri 14:05" further out.
std::string ShortReset(double at, double now);
/// "Resets 18:50" today, "Resets 14 Nov at 04:00" further out.
std::string LongReset(double at, double now);

/// Whether an agent's hooks were heard from: nothing while that is not known yet.
struct AgentLink {
    std::optional<bool> hooks;
    std::string Summary() const;
    bool operator==(const AgentLink&) const = default;
};
void to_json(Json& json, const AgentLink& value);
void from_json(const Json& json, AgentLink& value);

/// That an agent is done or waits, told once by the host to every device.
struct AgentNotice {
    uint64_t id = 0;
    SessionId session = 0;
    std::string name, folder;
    AgentState state;

    /// Nothing for a notice that is of no agent.
    static std::optional<AgentNotice> Of(const Json& notice);
    /// "is done", "needs permission", "stopped: limit reached".
    std::string Why() const;
    /// All of what it said or asks.
    std::string Full() const;
    /// Enough of it to decide without opening the session: the end of what was said.
    std::string Detail() const;
    bool IsDetailCut() const { return Full().size() > Detail().size(); }
    /// What it said or asks, without the choices, which a notification has as buttons.
    std::string Words() const;
    /// A question's choices, or a permission's where the host offers them. None for a question that
    /// takes several: a button would answer it with one.
    std::vector<std::string> Choices() const { return state.question.TakesSeveral() ? std::vector<std::string>{} : state.question.choices; }
    /// Whether a few words answer it. A permission has its buttons, or its session; signed out, an agent
    /// takes no instruction.
    bool TakesReply() const { return (state.kind == AgentState::Kind::Done && state.stopped != agent_stop::kSignIn) || state.kind == AgentState::Kind::Asking; }
};

/// The notices on show over the terminals: the newest on top, ten at most. As
/// clients/Sources/AgentTermProtocol/Notices/FloatingNotices.swift.
class FloatingNotices {
public:
    static constexpr size_t kMost = 10;
    static constexpr double kStays = 10;
    struct Shown {
        AgentNotice notice;
        /// When it goes by itself: nothing while its agent waits or the pointer is over it.
        std::optional<double> goes;
        bool isHovered = false;
    };

    explicit FloatingNotices(double stays = kStays) : stays_(stays) {}
    const std::vector<Shown>& All() const { return shown_; }
    double Stays() const { return stays_; }
    void Show(const AgentNotice& notice, double now);
    void Remove(uint64_t id);
    void RemoveOf(SessionId session);
    void Hover(uint64_t id, bool isOver, double now);
    /// Whether any went.
    bool Expire(double now);
    void Clear() { shown_.clear(); }
    /// Drops those `holds` is false of.
    template <typename Holds>
    void Keep(Holds holds) {
        std::erase_if(shown_, [&](const Shown& one) { return !holds(one.notice); });
    }

private:
    double stays_;
    std::vector<Shown> shown_;
};

/// How an agent that is not installed is installed, as its maker says to.
struct InstallGuide {
    std::string agent, name, command;
    /// With a package manager.
    std::optional<std::string> alternative;
    std::string docs;
    std::optional<std::string> needs;
    static std::optional<InstallGuide> For(const std::string& agent, const std::string& name, bool isWindows);
};

struct AgentSetupStep {
    std::string title, command;
    bool operator==(const AgentSetupStep&) const = default;
};
/// What of AgentTerm is in an agent's own configuration.
struct AgentSetupState {
    std::string agent, name;
    bool isInstalled = false;
    std::optional<bool> hooks, oldServer, statusLine, sharedServerOff;
    std::vector<AgentSetupStep> steps, removeSteps;
    std::optional<std::string> note, problem;
    bool IsSetUp() const { return hooks == true && oldServer != true && statusLine != false && sharedServerOff != false; }
    bool operator==(const AgentSetupState&) const = default;
};
struct AgentSetupReport {
    std::vector<AgentSetupState> agents;
    /// Those being changed now.
    std::vector<std::string> busy;
    bool NeedsSetup() const;
    bool operator==(const AgentSetupReport&) const = default;
};
void to_json(Json& json, const AgentSetupReport& value);
void from_json(const Json& json, AgentSetupReport& value);

}
