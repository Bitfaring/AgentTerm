#include "HostModel.h"

#include <algorithm>

#include "Channel.h"
#include "Files.h"
#include "HostKeeper.h"
#include "Log.h"
#include "Text.h"

namespace agentterm {

OpenTerminal::OpenTerminal(const SessionInfo& info, const Preferences& looks) : id(info.id), layoutId(info.LayoutId()), terminal(info.size, looks.scrollback) {
    terminal.SetLooks(looks.cursor, looks.cursorBlinks);
}

HostModel::HostModel(HostKeeper& keeper, ToWindow toWindow, const Preferences& looks, Events events)
    : HostModel({.keeper = &keeper, .port = LocalPort(), .token = LocalToken(), .name = std::string(channel::kAppName)}, &keeper, {}, ComputerName(), LocalPort(), std::move(toWindow), looks, std::move(events)) {}

HostModel::HostModel(const PairedHost& host, ToWindow toWindow, const Preferences& looks, Events events)
    : HostModel({.routes = host.routes, .port = host.port, .token = host.token, .name = ComputerName()}, nullptr, host.id, host.name, host.port, std::move(toWindow), looks, std::move(events)) {
    routes_ = host.routes, pairedToken_ = host.token;
}

HostModel::HostModel(const PairingInfo& info, ToWindow toWindow, const Preferences& looks, Events events)
    : HostModel({.routes = info.routes, .port = info.port, .code = info.code, .name = ComputerName()}, nullptr, {}, info.name, info.port, std::move(toWindow), looks, std::move(events)) {
    routes_ = info.routes;
}

HostModel::HostModel(HostLink::Target target, HostKeeper* keeper, std::string id, std::string name, uint16_t port, ToWindow toWindow, const Preferences& looks, Events events)
    : keeper_(keeper), id_(std::move(id)), name_(std::move(name)), port_(port), looks_(looks), events_(std::move(events)) {
    link_ = std::make_unique<HostLink>(std::move(target), std::move(toWindow),
        HostLink::Events{
            .changed = [this](HostLink::State state, const std::string& reason) { Changed(state, reason); },
            .message = [this](const Message& message) { Received(message); },
            .output = [this](SessionId session, const Bytes& data) { Output(session, data); },
        });
}

HostModel::~HostModel() { HostLink::Leave(std::move(link_)); }

void HostModel::TryAgain() {
    if (keeper_) keeper_->Forgive();
    link_->TryNow();
}

void HostModel::Send(std::string name, Json body) { link_->Send({std::move(name), std::move(body)}); }
void HostModel::SendUnnamed(std::string name, Json value) { link_->Send(Message::Of(std::move(name), std::move(value))); }

void HostModel::Changed(HostLink::State state, const std::string& reason) {
    // Trying again is not worth a flicker of what stands there.
    if (state == HostLink::State::Connecting && state_ == HostLink::State::Away) return;
    state_ = state;
    reason_ = reason;
    if (state != HostLink::State::Connected) {
        for (auto& [id, open] : terminals_) open->isAttached = false;
        code_.reset();
    }
    events_.changed();
}

void HostModel::Received(const Message& message) {
    try {
        Read(message);
    } catch (const Json::exception&) {
        Log("a message of the host had not what it should: " + message.name);
    }
    events_.changed();
}

void HostModel::Read(const Message& message) {
    const Json& body = message.body;
    const std::string& name = message.name;
    if (name == "welcome") {
        name_ = body.at("host").get<std::string>();
        release_ = body.value("release", std::string());
        Send("agents", {{"refresh", false}});
        if (IsLocal())
            SendUnnamed("appInFront", isInFront_);
        else
            Send("routes");
    } else if (name == "sessions") {
        TookSessions(body.at("_0").get<std::vector<SessionInfo>>());
    } else if (name == "folders") {
        folders_ = body.at("_0").get<std::vector<std::string>>();
        if (folder_ && std::find(folders_.begin(), folders_.end(), *folder_) == folders_.end()) folder_.reset();
    } else if (name == "tabLayout") {
        tabs_ = body.at("_0").get<TabLayout>();
    } else if (name == "agents") {
        agents_ = body.at("_0").get<std::vector<AgentInfo>>();
    } else if (name == "failures") {
        failures_ = body.at("_0").get<std::vector<PartFailure>>();
    } else if (name == "devices") {
        devices_ = body.at("_0").get<std::vector<DeviceInfo>>();
    } else if (name == "remoteWays") {
        ways_ = body.at("_0").get<std::vector<RemoteWayState>>();
    } else if (name == "pairingCode") {
        code_ = body.at("code").get<std::string>();
        codeEnds_ = body.at("expiresAt");
    } else if (name == "directory") {
        directory_ = body.at("_0").get<DirectoryListing>();
    } else if (name == "shellSettings") {
        shell_ = body.at("_0").get<ShellSettings>();
        loginShell_ = body.at("loginShell").get<std::string>();
        shells_ = body.at("shells").get<std::vector<std::string>>();
    } else if (name == "startAtLogin") {
        startsAtLogin_ = body.at("_0").get<bool>();
    } else if (name == "keepAwake") {
        keepsAwake_ = body.at("_0");
    } else if (name == "keepAwakeOptions") {
        awakeOptions_ = body.at("_0").get<KeepAwakeOptions>();
    } else if (name == "attached") {
        Attached(body);
    } else if (name == "replaying") {
        if (OpenTerminal* open = OpenOf(body.at("session"))) {
            open->isReplaying = true;
            open->have = body.at("from").get<int64_t>();
        }
    } else if (name == "replayed") {
        if (OpenTerminal* open = OpenOf(body.at("session"))) open->isReplaying = false;
    } else if (name == "resized") {
        if (OpenTerminal* open = OpenOf(body.at("session"))) {
            const auto size = body.at("size").get<TermSize>();
            if (size != open->terminal.Size()) open->terminal.Resize(size, cellWidth_, cellHeight_);
            open->isDriver = body.at("driver");
            open->by = Optional<SizeDriver>(body, "by");
        }
    } else if (name == "error") {
        events_.failed(body.at("_0").get<std::string>());
    } else if (name == "paired") {
        id_ = body.at("device").get<std::string>();
        pairedToken_ = body.at("token").get<std::string>();
        events_.paired({id_, name_, port_, pairedToken_, routes_});
    } else if (name == "routes") {
        const auto routes = body.at("_0").get<std::vector<Route>>();
        if (!routes.empty() && routes != routes_) {
            routes_ = routes;
            link_->SetRoutes(routes);
            if (!id_.empty()) events_.paired({id_, name_, port_, pairedToken_, routes_});
        }
    }
}

void HostModel::TookSessions(std::vector<SessionInfo> sessions) {
    // Where the selected one stood, for the one that takes its place once it ended.
    const auto before = Tabs();
    const auto place = std::find_if(before.begin(), before.end(), [this](const SessionInfo* session) { return session->LayoutId() == selected_; }) - before.begin();
    std::vector<std::string> live;
    for (const SessionInfo& session : sessions) live.push_back(session.LayoutId());
    sessions_ = std::move(sessions);
    tabs_.Sync(live, IsSessionTab);
    std::erase_if(terminals_, [this](const auto& one) { return !Find(one.first); });
    if (!Find(selected_)) {
        const auto tabs = Tabs();
        selected_ = tabs.empty() ? std::string() : tabs[std::min(size_t(place), tabs.size() - 1)]->LayoutId();
    }
    ReplaceOldHost();
    // After a connection that was lost, too.
    Follow();
}

void HostModel::ReplaceOldHost() {
    // The host outlives the app, so after an update the one that runs is the one before. It is
    // replaced as soon as that ends nobody's session.
    if (!keeper_ || release_.empty() || release_ == channel::kVersion || !sessions_.empty()) return;
    Log("the host is of release " + release_ + " and is replaced");
    release_.clear();
    keeper_->Stop();
    keeper_->Forgive();
}

void HostModel::Attached(const Json& body) {
    const auto info = body.at("_0").get<SessionInfo>();
    if (!Find(info.LayoutId())) sessions_.push_back(info);
    OpenTerminal& open = Open(info);
    open.isAttached = true;
    if (info.size != open.terminal.Size()) open.terminal.Resize(info.size, cellWidth_, cellHeight_);
    const auto request = Optional<int64_t>(body, "request");
    if (!request || *request != request_) return;
    // The one just started by this window.
    open.asked = info.size;
    selected_ = open.layoutId;
    Follow();
}

void HostModel::Output(SessionId id, const Bytes& data) {
    OpenTerminal* open = OpenOf(id);
    if (!open) return;
    open->terminal.Feed(data);
    if (open->have) *open->have += int64_t(data.size());
    const Bytes replies = open->terminal.TakeReplies();
    const auto copied = open->terminal.TakeCopied();
    if (!open->isReplaying) {
        if (!replies.empty()) link_->SendInput(id, replies);
        if (copied) events_.copied(*copied);
    }
    if (open->layoutId == selected_) events_.changed();
}

const SessionInfo* HostModel::Find(const std::string& layoutId) const {
    const auto found = std::find_if(sessions_.begin(), sessions_.end(), [&](const SessionInfo& session) { return session.LayoutId() == layoutId; });
    return found == sessions_.end() ? nullptr : &*found;
}

OpenTerminal* HostModel::ShownIn(const std::string& layoutId) {
    const auto found = terminals_.find(layoutId);
    return found == terminals_.end() ? nullptr : found->second.get();
}

OpenTerminal* HostModel::OpenOf(SessionId id) {
    for (auto& [layoutId, open] : terminals_)
        if (open->id == id) return open.get();
    return nullptr;
}

OpenTerminal& HostModel::Open(const SessionInfo& info) {
    auto& open = terminals_[info.LayoutId()];
    if (!open) open = std::make_unique<OpenTerminal>(info, looks_);
    return *open;
}

void HostModel::Follow() {
    const SessionInfo* session = Selected();
    if (!session || state_ != HostLink::State::Connected) return;
    OpenTerminal& open = Open(*session);
    if (!open.isAttached) {
        open.isAttached = true;
        open.asked = grid_;
        Json body = {{"session", open.id}, {"size", grid_}};
        SetOptional(body, "have", open.have);
        Send("attach", body);
    } else if (open.asked != grid_) {
        open.asked = grid_;
        Send("resize", {{"session", open.id}, {"size", grid_}});
    }
}

std::vector<const SessionInfo*> HostModel::Tabs() const {
    std::vector<const SessionInfo*> tabs;
    for (const std::string& id : tabs_.Order())
        if (const SessionInfo* session = Find(id)) tabs.push_back(session);
    // One that just started is not in the layout yet.
    for (const SessionInfo& session : sessions_)
        if (std::find(tabs.begin(), tabs.end(), &session) == tabs.end()) tabs.push_back(&session);
    return tabs;
}

std::vector<const SessionInfo*> HostModel::TabsIn(const std::optional<std::string>& folder) const {
    std::vector<const SessionInfo*> tabs = Tabs();
    std::erase_if(tabs, [&](const SessionInfo* session) {
        const auto isIn = [&](const std::string& path) { return SameIgnoringCase(path, session->cwd); };
        return folder ? !isIn(*folder) : std::any_of(folders_.begin(), folders_.end(), isIn);
    });
    return tabs;
}

void HostModel::Select(const SessionInfo& session) {
    selected_ = session.LayoutId();
    folder_.reset();
    for (const std::string& folder : folders_)
        if (SameIgnoringCase(folder, session.cwd)) folder_ = folder;
    Follow();
    events_.changed();
}

void HostModel::SelectFolder(const std::string& path) {
    folder_ = path;
    events_.changed();
}

void HostModel::SelectBeside(int by) {
    const auto tabs = Tabs();
    if (tabs.empty()) return;
    const int count = int(tabs.size());
    const int at = int(std::find(tabs.begin(), tabs.end(), Selected()) - tabs.begin()) % count;
    Select(*tabs[size_t(((at + by) % count + count) % count)]);
}

void HostModel::SetGrid(TermSize size, int cellWidth, int cellHeight) {
    size = size.Clamped();
    if (size == grid_ && cellWidth == cellWidth_ && cellHeight == cellHeight_) return;
    grid_ = size, cellWidth_ = cellWidth, cellHeight_ = cellHeight;
    Follow();
}

void HostModel::SetLooks(const Preferences& looks) {
    looks_ = looks;
    for (auto& [id, open] : terminals_) open->terminal.SetLooks(looks.cursor, looks.cursorBlinks);
}

void HostModel::Launch(const AgentInfo* agent) {
    CreateRequest request;
    if (agent) request.command = agent->id, request.title = agent->name;
    request.cwd = folder_;
    if (!folder_)
        if (const SessionInfo* session = Selected()) request.cwd = session->cwd;
    request.size = grid_;
    request.requestId = ++request_;
    SendUnnamed("create", request);
}

void HostModel::End(const SessionInfo& session) { Send("kill", {{"session", session.id}}); }

void HostModel::Type(const Bytes& data) {
    const OpenTerminal* open = Shown();
    if (open && !data.empty()) link_->SendInput(open->id, data);
}

void HostModel::TakeControl() {
    if (const OpenTerminal* open = Shown()) Send("takeControl", {{"session", open->id}, {"size", grid_}});
}

void HostModel::Pin(const SessionInfo& session, bool isPinned) {
    tabs_.SetPinned(session.LayoutId(), isPinned);
    SendUnnamed("setTabLayout", tabs_);
    events_.changed();
}

void HostModel::MoveTab(const std::string& id, const std::optional<std::string>& before) {
    if (before == id) return;
    TabLayout moved = tabs_;
    moved.MoveBefore(id, before);
    if (moved == tabs_) return;
    tabs_ = moved;
    SendUnnamed("setTabLayout", tabs_);
    events_.changed();
}

void HostModel::AddFolder(const std::string& path) {
    Send("addFolder", {{"path", path}});
    // Shown as chosen once the host says it is one.
    folder_ = path;
}

void HostModel::RemoveFolder(const std::string& path) { Send("removeFolder", {{"path", path}}); }

void HostModel::MoveFolder(const std::string& path, const std::optional<std::string>& before) {
    Json body = {{"path", path}};
    SetOptional(body, "before", before);
    Send("moveFolder", body);
}

void HostModel::Browse(const std::optional<std::string>& path) {
    directory_.reset();
    Json body = Json::object();
    SetOptional(body, "path", path);
    Send("listDirectory", body);
}

void HostModel::RefreshAgents() {
    agents_.reset();
    Send("agents", {{"refresh", true}});
}

void HostModel::AskForCode() { Send("createPairingCode"); }

void HostModel::DropCode() {
    if (code_) Send("cancelPairingCode");
    code_.reset();
}

void HostModel::CheckWays() { Send("checkRemoteWays"); }

void HostModel::TurnWay(RemoteWay way, bool isOn) { Send("setRemoteWay", {{"_0", WayId(way)}, {"on", isOn}}); }

void HostModel::RemoveDevice(const std::string& id) { Send("revokeDevice", {{"id", id}}); }

void HostModel::SetShell(const ShellSettings& settings) { SendUnnamed("setShellSettings", settings); }

void HostModel::SetStartAtLogin(bool isOn) { SendUnnamed("setStartAtLogin", isOn); }

void HostModel::SetKeepAwake(bool isOn) { SendUnnamed("setKeepAwake", isOn); }

void HostModel::SetAwakeOptions(const KeepAwakeOptions& options) { SendUnnamed("setKeepAwakeOptions", options); }

void HostModel::DismissFailure(const std::string& id) { Send("dismissFailure", {{"id", id}}); }

void HostModel::SayInFront(bool isInFront) {
    isInFront_ = isInFront;
    if (IsLocal()) SendUnnamed("appInFront", isInFront);
}

void HostModel::SayUsed() {
    if (IsLocal()) Send("used");
}

std::optional<std::string> HostModel::PairingLink() const {
    if (!code_) return std::nullopt;
    PairingInfo info;
    for (const RemoteWayState& way : ways_)
        if (way.on && way.readiness == "ready" && way.host) info.routes.push_back({way.way, *way.host});
    if (info.routes.empty()) return std::nullopt;
    info.port = port_;
    info.code = *code_;
    info.name = name_;
    return info.Link();
}

}
