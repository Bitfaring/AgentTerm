#include "Protocol.h"

#include <ctime>
#include <objbase.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <map>

#include "Text.h"

namespace agentterm {

double Now() {
    return std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
}

TermSize TermSize::Clamped() const {
    return {std::clamp(cols, 2, 1000), std::clamp(rows, 2, 1000)};
}

bool SessionInfo::IsBusy() const {
    // An agent whose state is not known is taken to be at work.
    if (agent || typedAgent) return !(state && state->kind == AgentState::Kind::Done) || (activity && activity->IsCompacting());
    return running == true;
}

std::optional<AgentMark> SessionInfo::Mark() const {
    if (activity && activity->IsCompacting() && !(state && state->IsWaiting())) return AgentMark::Working;
    return state ? std::optional(state->Mark()) : std::nullopt;
}

std::string SessionInfo::Help() const {
    const std::string at = activity && Mark() == AgentMark::Working ? activity->Words() : std::string();
    if (at.empty()) return state ? state->Help() : std::string();
    const bool isWorking = state && state->kind == AgentState::Kind::Working;
    return Capitalized(at) + (isWorking ? "\n" + state->Help() : "");
}

std::string SessionInfo::LayoutId() const {
    return "s:" + std::to_string(id) + ":" + std::to_string(int64_t(createdAt));
}

std::string WayId(RemoteWay way) {
    return way == RemoteWay::Local ? "local" : "tailscale";
}

std::string WayName(RemoteWay way) {
    return way == RemoteWay::Local ? "Local Network" : "Tailscale";
}

std::optional<RemoteWay> WayOf(std::string_view id) {
    for (const RemoteWay way : kRemoteWays)
        if (WayId(way) == id) return way;
    return std::nullopt;
}

std::string InUseWords(const std::optional<SizeDriver>& driver, TermSize size) {
    return "In use on " + (driver ? driver->name : "another device") + " · " + std::to_string(size.cols) + "×" + std::to_string(size.rows);
}

static std::string NewUuid() {
    GUID guid{};
    (void)CoCreateGuid(&guid);
    wchar_t text[40];
    StringFromGUID2(guid, text, 40);
    // Without its braces, as Swift writes one.
    return ToUtf8(std::wstring_view(text + 1, 36));
}

PartFailure PartFailure::Make(std::string part, std::optional<std::string> name, std::optional<std::string> reason) {
    PartFailure failure;
    failure.id = NewUuid();
    failure.part = std::move(part);
    failure.name = std::move(name);
    failure.at = Now();
    failure.reason = std::move(reason);
    return failure;
}

std::string ReachAdvice(const std::vector<Route>& routes, const std::string& device, const std::string& computer) {
    const auto has = [&](RemoteWay way) { return std::any_of(routes.begin(), routes.end(), [way](const Route& route) { return route.way == way; }); };
    const std::string open = " AgentTerm has to be open there.";
    if (has(RemoteWay::Local) && has(RemoteWay::Tailscale))
        return computer + " was tried over Local Network and Tailscale. Check that both are on the same network, or that Tailscale is connected on both. One is enough." + open;
    if (has(RemoteWay::Local)) return "Check that " + device + " and " + computer + " are on the same network." + open;
    return "Check that Tailscale is connected on " + device + " and on " + computer + "." + open;
}

std::string When(double at, double now) {
    const time_t moment = time_t(at), present = time_t(now);
    tm then{}, today{};
    localtime_s(&then, &moment);
    localtime_s(&today, &present);
    const bool isToday = then.tm_yday == today.tm_yday && then.tm_year == today.tm_year;
    if (isToday) return "at " + ClockTime(at);
    char day[32];
    strftime(day, sizeof day, "on %d %b at ", &then);
    return day + ClockTime(at);
}

namespace {

/// "Local Network address 192.168.1.3": the host names the way before the address, but for
/// Tailscale, as before there was another.
std::string ListenerAddress(const std::optional<std::string>& name) {
    if (!name) return "Tailscale address";
    for (const std::string way : {"Local Network", "Tailscale"})
        if (name->starts_with(way + " ")) return way + " address " + name->substr(way.size() + 1);
    return "Tailscale address " + *name;
}

}

std::string PartFailure::Headline(const std::optional<std::string>& computer) const {
    const std::string when = When(at, Now()), on = computer ? " on " + *computer : "";
    const std::string named = name ? "“" + *name + "”" : "a session";
    if (part == "session") return "The program of " + named + on + " stopped unexpectedly " + when + ".";
    if (part == "keepAwake") return "The computer" + on + " could not be kept awake " + when + (restarted ? ", and is kept awake again." : ".");
    if (part == "statusLine") return "The usage of " + named + on + " could not be saved " + when + ".";
    if (part == "push") return "A notification to " + (name ? "“" + *name + "”" : "a device") + " could not be sent through Apple" + on + " " + when + ".";
    if (part == "savedState") return "The host" + on + " could not read its " + name.value_or("saved state") + " " + when + ", and started without them.";
    if (part == "listener") return "Other devices cannot reach the host" + on + ": it could not listen on its " + ListenerAddress(name) + " " + when + ".";
    std::string what = computer ? "The host" + on : "The AgentTerm host";
    // A part this build does not know yet.
    if (part != "host") what = "A part of AgentTerm (" + part + (name ? ", " + *name : "") + ")" + on;
    return what + " stopped unexpectedly " + when + (broken ? " and keeps stopping, so it is not started again by itself." : restarted ? " and was started again." : " and could not be started again.");
}

std::string PartFailure::Details() const {
    std::string text;
    if (part == "keepAwake" || part == "statusLine" || part == "push" || part == "savedState") {
        // Nothing ends with these: what they are for stops.
    } else if (part == "listener") {
        text = "It is tried again every 15 seconds, and this goes once it listens. Quit what else uses the port there, or connect that network again.";
    } else if (part == "session") {
        text = "Its session ended.";
    } else if (ended.empty()) {
        text = "No session was running in it.";
    } else {
        text = ended.size() == 1 ? "Its session ended: " : "Its " + std::to_string(ended.size()) + " sessions ended: ";
        for (size_t index = 0; index < ended.size(); ++index) text += (index ? ", " : "") + ended[index].name;
        text += ".";
    }
    if (reason && !reason->empty()) text += (text.empty() ? "" : " ") + *reason;
    return text;
}

void to_json(Json& json, const TermSize& value) { json = {{"cols", value.cols}, {"rows", value.rows}}; }

void from_json(const Json& json, TermSize& value) {
    // A size past any screen is brought within bounds rather than wrapped around.
    const auto read = [&](const char* key) { return int(std::clamp<double>(json.at(key).get<double>(), -1'000'000, 1'000'000)); };
    value = {read("cols"), read("rows")};
}

void to_json(Json& json, const SessionInfo& value) {
    json = {{"id", value.id}, {"title", value.title}, {"cwd", value.cwd}, {"size", value.size}, {"createdAt", value.createdAt}};
    SetOptional(json, "agent", value.agent);
    SetOptional(json, "summary", value.summary);
    SetOptional(json, "conversationID", value.conversationId);
    SetOptional(json, "usage", value.usage);
    SetOptional(json, "state", value.state);
    SetOptional(json, "activity", value.activity);
    SetOptional(json, "stateNote", value.stateNote);
    SetOptional(json, "unseen", value.unseen);
    SetOptional(json, "typedAgent", value.typedAgent);
    SetOptional(json, "link", value.link);
    SetOptional(json, "running", value.running);
}

void from_json(const Json& json, SessionInfo& value) {
    json.at("id").get_to(value.id);
    json.at("title").get_to(value.title);
    json.at("cwd").get_to(value.cwd);
    json.at("size").get_to(value.size);
    json.at("createdAt").get_to(value.createdAt);
    value.agent = Optional<std::string>(json, "agent");
    value.summary = Optional<std::string>(json, "summary");
    value.conversationId = Optional<std::string>(json, "conversationID");
    value.usage = Optional<SessionUsage>(json, "usage");
    value.state = Optional<AgentState>(json, "state");
    value.activity = Optional<AgentActivity>(json, "activity");
    value.stateNote = Optional<std::string>(json, "stateNote");
    value.unseen = Optional<bool>(json, "unseen");
    value.typedAgent = Optional<std::string>(json, "typedAgent");
    value.link = Optional<AgentLink>(json, "link");
    value.running = Optional<bool>(json, "running");
}

void to_json(Json& json, const CreateRequest& value) {
    json = {{"size", value.size}};
    SetOptional(json, "command", value.command);
    SetOptional(json, "cwd", value.cwd);
    SetOptional(json, "title", value.title);
    SetOptional(json, "typed", value.typed);
    SetOptional(json, "requestID", value.requestId);
}

void from_json(const Json& json, CreateRequest& value) {
    json.at("size").get_to(value.size);
    value.command = Optional<std::string>(json, "command");
    value.cwd = Optional<std::string>(json, "cwd");
    value.title = Optional<std::string>(json, "title");
    value.typed = Optional<std::string>(json, "typed");
    value.requestId = Optional<int64_t>(json, "requestID");
}

void to_json(Json& json, const AgentInfo& value) {
    json = {{"id", value.id}, {"name", value.name}};
    SetOptional(json, "path", value.path);
}

void from_json(const Json& json, AgentInfo& value) {
    json.at("id").get_to(value.id);
    json.at("name").get_to(value.name);
    value.path = Optional<std::string>(json, "path");
}

void to_json(Json& json, const DeviceInfo& value) {
    json = {{"id", value.id}, {"name", value.name}, {"pairedAt", value.pairedAt}, {"isConnected", value.isConnected}};
    SetOptional(json, "lastSeenAt", value.lastSeenAt);
    SetOptional(json, "kind", value.kind);
}

void from_json(const Json& json, DeviceInfo& value) {
    json.at("id").get_to(value.id);
    json.at("name").get_to(value.name);
    json.at("pairedAt").get_to(value.pairedAt);
    json.at("isConnected").get_to(value.isConnected);
    value.lastSeenAt = Optional<double>(json, "lastSeenAt");
    value.kind = Optional<std::string>(json, "kind");
}

static RemoteWay WayIn(const Json& json) {
    const auto way = WayOf(json.at("way").get<std::string>());
    if (!way) throw std::invalid_argument("a way that is not known");
    return *way;
}

void to_json(Json& json, const Route& value) { json = {{"way", WayId(value.way)}, {"host", value.host}}; }

void from_json(const Json& json, Route& value) { value = {WayIn(json), json.at("host").get<std::string>()}; }

void to_json(Json& json, const RemoteWayState& value) {
    json = {{"way", WayId(value.way)}, {"on", value.on}, {"readiness", value.readiness}};
    SetOptional(json, "host", value.host);
}

void from_json(const Json& json, RemoteWayState& value) {
    value = {WayIn(json), json.at("on").get<bool>(), json.at("readiness").get<std::string>(), Optional<std::string>(json, "host")};
}

void to_json(Json& json, const SizeDriver& value) {
    json = {{"name", value.name}};
    SetOptional(json, "kind", value.kind);
}

void from_json(const Json& json, SizeDriver& value) { value = {json.at("name").get<std::string>(), Optional<std::string>(json, "kind")}; }

void to_json(Json& json, const KeepAwakeOptions& value) {
    json = {{"display", value.display}, {"onlyOnPower", value.onlyOnPower}, {"onlyWhileWorking", value.onlyWhileWorking}};
    SetOptional(json, "minutes", value.minutes);
    SetOptional(json, "until", value.until);
}

void from_json(const Json& json, KeepAwakeOptions& value) {
    value.display = json.value("display", false);
    value.onlyOnPower = json.value("onlyOnPower", false);
    value.onlyWhileWorking = json.value("onlyWhileWorking", false);
    value.minutes = Optional<int64_t>(json, "minutes");
    value.until = Optional<double>(json, "until");
}

void to_json(Json& json, const ShellSettings& value) {
    json = {{"startup", value.startup}};
    SetOptional(json, "program", value.program);
}

void from_json(const Json& json, ShellSettings& value) { value = {Optional<std::string>(json, "program"), json.at("startup").get<std::string>()}; }

void to_json(Json& json, const DirectoryListing& value) {
    json = {{"path", value.path}, {"folders", value.folders}, {"isHome", value.isHome}};
    SetOptional(json, "parent", value.parent);
}

void from_json(const Json& json, DirectoryListing& value) {
    value = {json.at("path").get<std::string>(), Optional<std::string>(json, "parent"), json.at("folders").get<std::vector<std::string>>(), json.at("isHome").get<bool>()};
}

void to_json(Json& json, const EndedSession& value) {
    json = {{"name", value.name}, {"cwd", value.cwd}};
    SetOptional(json, "agent", value.agent);
}

void from_json(const Json& json, EndedSession& value) {
    value = {json.at("name").get<std::string>(), json.at("cwd").get<std::string>(), Optional<std::string>(json, "agent")};
}

void to_json(Json& json, const PartFailure& value) {
    json = {{"id", value.id}, {"part", value.part}, {"at", value.at}, {"ended", value.ended}, {"restarted", value.restarted}, {"broken", value.broken}};
    SetOptional(json, "name", value.name);
    SetOptional(json, "reason", value.reason);
}

void from_json(const Json& json, PartFailure& value) {
    json.at("id").get_to(value.id);
    json.at("part").get_to(value.part);
    json.at("at").get_to(value.at);
    json.at("ended").get_to(value.ended);
    json.at("restarted").get_to(value.restarted);
    json.at("broken").get_to(value.broken);
    value.name = Optional<std::string>(json, "name");
    value.reason = Optional<std::string>(json, "reason");
}

std::optional<Message> Message::Decode(std::string_view text) {
    const auto json = ParseJson(text);
    if (!json || !json->is_object() || json->size() != 1 || !json->begin()->is_object()) return std::nullopt;
    return Message{json->begin().key(), *json->begin()};
}

namespace {

enum class Kind { Text, Texts, Bool, Whole, Session, Size, Create, Layout, KeepAwake, Shell, Object, State, Way };

struct Field {
    const char* name;
    Kind kind;
    bool isOptional = false;
};

template <typename Value>
bool Reads(const Json& json) {
    try {
        (void)json.get<Value>();
        return true;
    } catch (const std::exception&) {
        return false;
    }
}

bool IsWhole(const Json& json) {
    return json.is_number() && std::floor(json.get<double>()) == json.get<double>();
}

bool Is(const Json& json, Kind kind) {
    switch (kind) {
    case Kind::Text: return json.is_string();
    case Kind::Texts: return json.is_array() && Reads<std::vector<std::string>>(json);
    case Kind::Bool: return json.is_boolean();
    case Kind::Whole: return IsWhole(json);
    case Kind::Session: return IsWhole(json) && json.get<double>() >= 0 && json.get<double>() <= UINT32_MAX;
    case Kind::Size: return json.is_object() && json.contains("cols") && json.contains("rows") && IsWhole(json["cols"]) && IsWhole(json["rows"]);
    case Kind::Create: return json.is_object() && json.contains("size") && Is(json["size"], Kind::Size) && Reads<CreateRequest>(json);
    case Kind::Layout: return json.is_object() && Reads<std::vector<std::string>>(json.value("order", Json())) && Reads<std::vector<std::string>>(json.value("pinned", Json()));
    case Kind::KeepAwake: return json.is_object() && Reads<KeepAwakeOptions>(json);
    case Kind::Shell: return json.is_object() && Reads<ShellSettings>(json);
    case Kind::Object: return json.is_object();
    case Kind::State: return json.is_object() && Reads<AgentState>(json);
    case Kind::Way: return json.is_string() && WayOf(json.get<std::string>());
    }
    return false;
}

const std::map<std::string, std::vector<Field>, std::less<>>& ClientMessages() {
    static const std::map<std::string, std::vector<Field>, std::less<>> kMessages = {
        {"hello", {{"token", Kind::Text}, {"client", Kind::Text}, {"kind", Kind::Text, true}}},
        {"pair", {{"code", Kind::Text}, {"device", Kind::Text}, {"kind", Kind::Text, true}}},
        {"createPairingCode", {}},
        {"cancelPairingCode", {}},
        {"listDevices", {}},
        {"revokeDevice", {{"id", Kind::Text}}},
        {"setRemoteWay", {{"_0", Kind::Way}, {"on", Kind::Bool}}},
        {"checkRemoteWays", {}},
        {"routes", {}},
        {"list", {}},
        {"agents", {{"refresh", Kind::Bool}}},
        {"create", {{"_0", Kind::Create}}},
        {"attach", {{"session", Kind::Session}, {"size", Kind::Size}, {"have", Kind::Whole, true}, {"history", Kind::Whole, true}}},
        {"detach", {{"session", Kind::Session}}},
        {"resize", {{"session", Kind::Session}, {"size", Kind::Size}}},
        {"takeControl", {{"session", Kind::Session}, {"size", Kind::Size}}},
        {"kill", {{"session", Kind::Session}}},
        {"addFolder", {{"path", Kind::Text}}},
        {"removeFolder", {{"path", Kind::Text}}},
        {"moveFolder", {{"path", Kind::Text}, {"before", Kind::Text, true}}},
        {"accountUsage", {{"refresh", Kind::Bool}}},
        {"setTabLayout", {{"_0", Kind::Layout}}},
        {"setStartAtLogin", {{"_0", Kind::Bool}}},
        {"setKeepAwake", {{"_0", Kind::Bool}}},
        {"setKeepAwakeOptions", {{"_0", Kind::KeepAwake}}},
        {"agentSetupStatus", {}},
        {"runAgentSetup", {{"agent", Kind::Text, true}, {"remove", Kind::Bool}}},
        {"listDirectory", {{"path", Kind::Text, true}}},
        {"dismissFailure", {{"id", Kind::Text}}},
        {"setShellSettings", {{"_0", Kind::Shell}}},
        {"answer", {{"session", Kind::Session}, {"to", Kind::State}, {"text", Kind::Text}, {"picked", Kind::Texts, true}}},
        {"appInFront", {{"_0", Kind::Bool}}},
        {"deviceInBackground", {{"_0", Kind::Bool}}},
        {"noticeSeen", {{"session", Kind::Session}, {"state", Kind::State}}},
        {"used", {}},
        {"pushRegister", {{"_0", Kind::Object}}},
        {"pushUnregister", {}},
        {"handleNotice", {{"id", Kind::Whole}, {"how", Kind::Text}}},
        {"liveActivity", {{"token", Kind::Text, true}, {"startToken", Kind::Text, true}}},
        {"savePicture", {{"id", Kind::Whole}, {"session", Kind::Session}, {"data", Kind::Text}}},
        {"readFile", {{"id", Kind::Whole}, {"session", Kind::Session}, {"path", Kind::Text}}},
        {"openWeb", {{"id", Kind::Whole}, {"port", Kind::Whole}}},
        // A connection's number is the size of a session's.
        {"tunnelOpen", {{"id", Kind::Session}, {"port", Kind::Whole}}},
        {"tunnelTook", {{"id", Kind::Session}, {"bytes", Kind::Whole}}},
        {"tunnelClose", {{"id", Kind::Session}}},
    };
    return kMessages;
}

}

bool IsClientMessage(const Message& message) {
    const auto found = ClientMessages().find(message.name);
    if (found == ClientMessages().end()) return false;
    return std::all_of(found->second.begin(), found->second.end(), [&](const Field& field) {
        const auto value = message.body.find(field.name);
        if (value == message.body.end() || value->is_null()) return field.isOptional;
        return Is(*value, field.kind);
    });
}

}
