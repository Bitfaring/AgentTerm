#pragma once
#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "Agents.h"
#include "Frame.h"
#include "Json.h"

// The messages of clients/Sources/AgentTermProtocol, as Swift writes and reads them.

namespace agentterm {

inline constexpr int kProtocolVersion = 48;

/// Seconds since 1970, as every date in a message.
double Now();

struct TermSize {
    int cols = 80;
    int rows = 24;

    TermSize Clamped() const;
    bool operator==(const TermSize&) const = default;
};

struct SessionInfo {
    SessionId id = 0;
    std::string title;
    std::string cwd;
    TermSize size;
    double createdAt = 0;
    /// "claude", "codex", "agy", "copilot"; nothing for a shell or another program.
    std::optional<std::string> agent;
    /// What the session is about.
    std::optional<std::string> summary;
    std::optional<std::string> conversationId;
    std::optional<SessionUsage> usage;
    std::optional<AgentState> state;
    /// What its agent is at while it works, as far as it says.
    std::optional<AgentActivity> activity;
    /// Why the state is not known, in a sentence.
    std::optional<std::string> stateNote;
    std::optional<bool> unseen;
    /// An agent typed by hand in this shell, while it runs.
    std::optional<std::string> typedAgent;
    std::optional<AgentLink> link;
    /// Whether ending it stops a program at work; nothing for an agent's session.
    std::optional<bool> running;

    /// The agent it runs, typed by hand or not; empty for a shell.
    std::string AgentId() const { return agent ? *agent : typedAgent.value_or(""); }
    std::string DisplayName() const { return summary ? *summary : title; }
    bool IsBusy() const;
    /// An agent asked to compact is done with its turn still, and works. Nothing when what it does is not
    /// known.
    std::optional<AgentMark> Mark() const;
    /// What it does, for the tip of its mark and for a screen reader: what it is at while it works, else
    /// its state with what it asks or said. Empty when that is not known.
    std::string Help() const;
    /// Its name in a `TabLayout`. A session's number starts over with every host, so the moment it
    /// was started is part of the name.
    std::string LayoutId() const;
    bool operator==(const SessionInfo&) const = default;
};

struct CreateRequest {
    std::optional<std::string> command;
    std::optional<std::string> cwd;
    std::optional<std::string> title;
    TermSize size;
    /// Typed into it once it started, without Return.
    std::optional<std::string> typed;
    std::optional<int64_t> requestId;
};

struct AgentInfo {
    std::string id;
    std::string name;
    std::optional<std::string> path;
    bool operator==(const AgentInfo&) const = default;
};

struct DeviceInfo {
    std::string id;
    std::string name;
    double pairedAt = 0;
    std::optional<double> lastSeenAt;
    bool isConnected = false;
    std::optional<std::string> kind;
};

enum class RemoteWay { Local, Tailscale };
inline constexpr RemoteWay kRemoteWays[] = {RemoteWay::Local, RemoteWay::Tailscale};
/// As messages and links have it: "local", "tailscale".
std::string WayId(RemoteWay way);
std::string WayName(RemoteWay way);
std::optional<RemoteWay> WayOf(std::string_view id);

struct Route {
    RemoteWay way = RemoteWay::Tailscale;
    std::string host;
    bool operator==(const Route&) const = default;
};
/// What to look at when a computer does not answer by any of the ways it was tried.
std::string ReachAdvice(const std::vector<Route>& routes, const std::string& device, const std::string& computer);

struct RemoteWayState {
    RemoteWay way = RemoteWay::Local;
    bool on = true;
    /// "ready", "notInstalled", "needsLogin", "notConnected".
    std::string readiness = "notConnected";
    std::optional<std::string> host;
    bool operator==(const RemoteWayState&) const = default;
};

/// Which device decides a session's size.
struct SizeDriver {
    std::string name;
    std::optional<std::string> kind;
    bool operator==(const SizeDriver&) const = default;
};
/// What stands over a terminal while another device decides its size.
std::string InUseWords(const std::optional<SizeDriver>& driver, TermSize size);

struct KeepAwakeOptions {
    bool display = false;
    bool onlyOnPower = false;
    std::optional<int64_t> minutes;
    std::optional<double> until;
    bool onlyWhileWorking = false;
    bool operator==(const KeepAwakeOptions&) const = default;
};

struct ShellSettings {
    std::optional<std::string> program;
    std::string startup;
    bool operator==(const ShellSettings&) const = default;
};

struct DirectoryListing {
    std::string path;
    std::optional<std::string> parent;
    std::vector<std::string> folders;
    bool isHome = false;
};

struct EndedSession {
    std::string name;
    std::string cwd;
    std::optional<std::string> agent;
};

/// "at 14:02" today, "on 12 Nov at 14:02" before.
std::string When(double at, double now);

/// A part of AgentTerm that stopped without being asked to.
struct PartFailure {
    std::string id;
    std::string part;
    std::optional<std::string> name;
    double at = 0;
    std::vector<EndedSession> ended;
    bool restarted = false;
    bool broken = false;
    std::optional<std::string> reason;

    static PartFailure Make(std::string part, std::optional<std::string> name, std::optional<std::string> reason);
    /// What stopped, in a sentence for the user.
    /// `computer` names the one the host is on when it is not this one.
    std::string Headline(const std::optional<std::string>& computer = std::nullopt) const;
    /// What ended with it, and why it stopped when that is known.
    std::string Details() const;
};

void to_json(Json& json, const TermSize& value);
void from_json(const Json& json, TermSize& value);
void to_json(Json& json, const SessionInfo& value);
void from_json(const Json& json, SessionInfo& value);
void to_json(Json& json, const CreateRequest& value);
void from_json(const Json& json, CreateRequest& value);
void to_json(Json& json, const AgentInfo& value);
void from_json(const Json& json, AgentInfo& value);
void to_json(Json& json, const DeviceInfo& value);
void from_json(const Json& json, DeviceInfo& value);
void to_json(Json& json, const Route& value);
void from_json(const Json& json, Route& value);
void to_json(Json& json, const RemoteWayState& value);
void from_json(const Json& json, RemoteWayState& value);
void to_json(Json& json, const SizeDriver& value);
void from_json(const Json& json, SizeDriver& value);
void to_json(Json& json, const KeepAwakeOptions& value);
void from_json(const Json& json, KeepAwakeOptions& value);
void to_json(Json& json, const ShellSettings& value);
void from_json(const Json& json, ShellSettings& value);
void to_json(Json& json, const DirectoryListing& value);
void from_json(const Json& json, DirectoryListing& value);
void to_json(Json& json, const EndedSession& value);
void from_json(const Json& json, EndedSession& value);
void to_json(Json& json, const PartFailure& value);
void from_json(const Json& json, PartFailure& value);

/// A message either way: Swift writes a case with its values as an object with the case's name as
/// its only key, `{"attach":{"session":1,"size":{…}}}`, a value without a name as `_0`.
struct Message {
    std::string name;
    Json body = Json::object();

    std::string Encoded() const { return Dump(Json{{name, body}}); }
    /// Nothing when it is no message.
    static std::optional<Message> Decode(std::string_view text);
    static Message Of(std::string name, Json unnamed) { return {std::move(name), Json{{"_0", std::move(unnamed)}}}; }
};

/// Whether a client's message is one of this protocol, with all it has to hold of the right kind:
/// what the host then reads of it is there.
bool IsClientMessage(const Message& message);

}
