#include "HostModel.h"

#include <algorithm>

#include "Channel.h"
#include "Files.h"
#include "HostKeeper.h"
#include "HostMatch.h"
#include "Log.h"
#include "Text.h"

namespace agentterm {

namespace {

/// What a host's error says. Most are sentences for the user; these few are codes.
std::string ErrorWordsFor(const std::string& text, const std::string& where) {
    if (text == "malformed message") return "The AgentTerm on " + where + " is from an older release and cannot do this. Update it, and restart its host.";
    if (text == "not allowed") return "Only " + where + "'s own app can do this.";
    if (text == kUnreadableMessage) return "Something " + where + " sent could not be read, so what it said is not shown. Restart the host if something looks wrong.";
    if (text == "message too large") return "What was sent to " + where + " was larger than 64 MB, so it was not done. Send less at once.";
    return text;
}

/// Nothing for what the window only shows: a failure is told of when it stopped work.
std::optional<HostModel::Told> ToldOf(const Json& notice, const std::optional<std::string>& computer) {
    if (const auto agent = AgentNotice::Of(notice))
        return HostModel::Told{agent->id, agent->name + " " + agent->Why(), agent->Words(), agent->folder, agent->session, agent->state, agent->Choices(), agent->TakesReply()};
    const Json& kind = notice.at("kind");
    if (!kind.contains("failure")) return std::nullopt;
    const auto failure = kind["failure"].at("_0").get<PartFailure>();
    if (failure.part != "host" && failure.part != "session") return std::nullopt;
    return HostModel::Told{.id = notice.at("id"), .title = failure.Headline(computer), .text = failure.Details()};
}

}

/// Of a terminal nobody looks at, how many lines above its screen are kept.
constexpr int kLinesOutOfSight = 500;
/// How many the host keeps of each: a terminal that has more is the only one that has them.
constexpr int kLinesOfHost = 10'000;

/// The first protocol a message is in, of those added since 33. A host before it would answer
/// "malformed message", which says nothing more than that it is an older one.
static int ProtocolOf(const std::string& message) {
    if (message == "deviceInBackground") return 36;
    if (message == "setRemoteWay" || message == "checkRemoteWays") return 46;
    if (message == "routes") return 47;
    return 0;
}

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
    if (const auto kept = looks.splits.find(id_); kept != looks.splits.end()) splits_ = kept->second;
    if (const auto stays = Variable("AGENTTERM_NOTICE_SECONDS")) notices_ = FloatingNotices(std::max(0.1, std::atof(stays->c_str())));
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

void HostModel::Send(std::string name, Json body) {
    if (protocol_ && *protocol_ < ProtocolOf(name)) return;
    link_->Send({std::move(name), std::move(body)});
}
void HostModel::SendUnnamed(std::string name, Json value) {
    Message message = Message::Of(std::move(name), std::move(value));
    Send(std::move(message.name), std::move(message.body));
}

void HostModel::Changed(HostLink::State state, const std::string& reason) {
    // Trying again is not worth a flicker of what stands there.
    if (state == HostLink::State::Connecting && state_ == HostLink::State::Away) return;
    state_ = state;
    reason_ = reason;
    if (state == HostLink::State::Connected) saidKeysDropped_ = false;
    if (state == HostLink::State::Refused && reason == kNotKnownThere) events_.unknown();
    if (state != HostLink::State::Connected) {
        protocol_.reset();
        for (auto& [id, open] : terminals_) open->isAttached = false;
        code_.reset();
        setup_.reset();
        notices_.Clear();
        told_.clear();
        for (auto& [project, split] : splits_) split.StopWaiting();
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
        protocol_ = body.value("version", 0);
        Compare(body);
        saysInUse_ = true;
        Send("agents", {{"refresh", false}});
        Send("accountUsage", {{"refresh", false}});
        // What an agent misses here is offered by itself.
        if (IsLocal()) AskForSetup(), SendUnnamed("appInFront", isActive_);
        else Send("routes");
    } else if (name == "sessions") {
        TookSessions(body.at("_0").get<std::vector<SessionInfo>>());
    } else if (name == "folders") {
        const auto before = AllMembers();
        folders_ = body.at("_0").get<std::vector<std::string>>();
        const auto isListed = [this](const std::string& path) { return std::find(folders_.begin(), folders_.end(), path) != folders_.end(); };
        // One just added is picked before the host has it in its list.
        if (adding_ && isListed(*adding_)) SelectFolder(*std::exchange(adding_, std::nullopt));
        if (!folder_ || !isListed(*folder_)) folder_ = folders_.empty() ? std::nullopt : std::optional(folders_.front());
        if (!isListed(picked_)) picked_.clear();
        if (!project_.empty() && !isListed(project_)) project_.clear();
        if (!Selected() && project_.empty() && MembersOf({}).empty() && folder_) project_ = *folder_;
        Tidy(before);
    } else if (name == "tabLayout") {
        KeepShown();
        tabs_ = body.at("_0").get<TabLayout>();
        order_.reset();
    } else if (name == "accountUsage") {
        accounts_.clear();
        for (AccountUsage& account : body.at("_0").get<std::vector<AccountUsage>>()) accounts_[account.agent] = std::move(account);
    } else if (name == "agentSetup") {
        setup_ = body.at("_0").get<AgentSetupReport>();
        events_.setUp();
    } else if (name == "notice") {
        const Json& notice = body.at("_0");
        if (notice.contains("handled")) return;
        if (const auto told = ToldOf(notice, IsLocal() ? std::nullopt : std::optional(name_))) told_[told->id] = *told;
        if (const auto agent = AgentNotice::Of(notice)) {
            notices_.Show(*agent, Now());
            // Not of what is being looked at, which goes at once.
            if (std::any_of(notices_.All().begin(), notices_.All().end(), [&](const auto& one) { return one.notice.id == agent->id; })) events_.noticed(agent->name + " " + agent->Why());
        }
    } else if (name == "noticeAlert") {
        const auto own = Optional<Json>(body, "notice");
        const auto kept = told_.find(body.at("id").get<uint64_t>());
        const auto due = own ? ToldOf(*own, IsLocal() ? std::nullopt : std::optional(name_)) : kept != told_.end() ? std::optional(kept->second) : std::nullopt;
        if (due) events_.alert(*due);
    } else if (name == "noticeHandled") {
        const auto id = body.at("id").get<uint64_t>();
        told_.erase(id);
        notices_.Remove(id);
        events_.handled(id);
    } else if (name == "macInUse") {
        saysInUse_ = body.at("_0").get<bool>();
    } else if (name == "agents") {
        agents_ = body.at("_0").get<std::vector<AgentInfo>>();
        isLooking_ = false;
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
            const auto from = body.at("from").get<int64_t>();
            open->isReplaying = true;
            open->startsOver = open->have != from;
            open->have = from;
        }
    } else if (name == "replayed") {
        if (OpenTerminal* open = OpenOf(body.at("session"))) open->isReplaying = open->startsOver = false;
    } else if (name == "resized") {
        if (OpenTerminal* open = OpenOf(body.at("session"))) {
            const auto size = body.at("size").get<TermSize>();
            if (size != open->terminal.Size()) open->terminal.Resize(size, cellWidth_, cellHeight_);
            open->isDriver = body.at("driver");
            open->by = Optional<SizeDriver>(body, "by");
        }
    } else if (name == "error") {
        Refused(body.at("_0").get<std::string>(), Optional<int64_t>(body, "request"));
    } else if (name == "paired") {
        id_ = body.at("device").get<std::string>();
        pairedToken_ = body.at("token").get<std::string>();
        events_.paired({id_, name_, port_, pairedToken_, routes_});
    } else if (name == "routes") {
        auto routes = body.at("_0").get<std::vector<Route>>();
        // A way it does not name now is kept as it was: trying it costs nothing, and it may be back.
        for (const Route& known : routes_)
            if (std::none_of(routes.begin(), routes.end(), [&](const Route& one) { return one.way == known.way; })) routes.push_back(known);
        if (!routes.empty() && routes != routes_) {
            routes_ = routes;
            link_->SetRoutes(routes);
            if (!id_.empty()) events_.paired({id_, name_, port_, pairedToken_, routes_});
        }
    }
}

void HostModel::TookSessions(std::vector<SessionInfo> sessions) {
    const auto before = AllMembers();
    const std::string front = selected_;
    std::vector<std::string> live;
    for (const SessionInfo& session : sessions) live.push_back(session.LayoutId());
    const auto stateOf = [this](const std::string& id) { const SessionInfo* one = Find(id); return one ? one->state : std::nullopt; };
    const std::optional<AgentState> stateBefore = stateOf(front);
    sessions_ = std::move(sessions);
    tabs_.Sync(live, IsSessionTab);
    order_.reset();
    // Only now: the order points at the sessions, and the ones it had are gone.
    if (const auto now = stateOf(front); now != stateBefore && events_.stateInFront) events_.stateInFront(stateBefore, now);
    std::erase_if(terminals_, [this](const auto& one) { return !Find(one.first); });
    notices_.Keep([this](const AgentNotice& notice) {
        const SessionInfo* session = Find(notice.session);
        return session && session->state == notice.state;
    });
    Tidy(before);
    if (!isListed_ && !sessions_.empty()) {
        // As the window opens: the project of the first one, with the tab the keyboard was in.
        isListed_ = true;
        project_ = ProjectOf(sessions_.front());
        AdoptFront();
    }
    // Which one is in front may have changed with them.
    if (selected_ != front) SeeFront();
    AttachRest();
    ReplaceOldHost();
}

void HostModel::AttachRest() {
    for (const SessionInfo& session : sessions_) {
        const std::string layoutId = session.LayoutId();
        // Those are asked for in the size they have here, as they are drawn.
        if (layoutId == selected_ || std::find(onShow_.begin(), onShow_.end(), layoutId) != onShow_.end()) continue;
        const bool isNew = !terminals_.contains(layoutId);
        OpenTerminal& open = Open(session);
        if (open.isAttached) continue;
        open.isAttached = true;
        open.asked = open.fitting = session.size;
        // The last lines, so that it stands there at once when it is looked at.
        if (isNew) open.keepsFewLines = true, open.terminal.KeepLines(kLinesOutOfSight);
        Json body = {{"session", open.id}, {"size", session.size}};
        SetOptional(body, "have", open.have);
        if (open.keepsFewLines) body["history"] = kLinesOutOfSight;
        Send("attach", body);
    }
}

std::map<std::string, TabSplit::Members> HostModel::AllMembers() const {
    std::map<std::string, TabSplit::Members> all;
    for (const auto& [id, session] : Order()) all[ProjectOf(*session)].push_back(id);
    return all;
}

void HostModel::Tidy(const std::map<std::string, TabSplit::Members>& before) {
    const auto now = AllMembers();
    const auto kept = splits_;
    for (const auto& [project, members] : now) splits_.try_emplace(project);
    for (auto& [project, split] : splits_) {
        const auto there = now.find(project), then = before.find(project);
        const TabSplit::Members& members = there == now.end() ? TabSplit::Members{} : there->second;
        // The left's own ended: the one before it in the strip, or else after it, takes its place.
        std::string next;
        if (then != before.end()) {
            const std::string own = split.Tab(SplitPart::Main, then->second);
            const auto isLeft = [&](const std::string& id) { return std::find(members.begin(), members.end(), id) != members.end(); };
            const auto at = std::find(then->second.begin(), then->second.end(), own);
            for (auto one = at; one != then->second.begin() && next.empty();)
                if (isLeft(*--one)) next = *one;
        }
        split.Tidy(members, next);
    }
    // Before the host said its sessions there is nothing to tidy by: what was kept waits.
    if (!isListed_ && sessions_.empty()) splits_ = kept;
    else std::erase_if(splits_, [&](const auto& one) { return !now.contains(one.first) && one.second.Waits().empty(); });
    if (splits_ != kept) events_.arranged();
    if (const SessionInfo* session = Selected()) project_ = ProjectOf(*session);
    const std::string picked = picked_;
    AdoptFront();
    picked_ = picked;
}

void HostModel::KeepShown() {
    for (const auto& [project, members] : AllMembers()) splits_[project].Keep(members);
}

void HostModel::AdoptFront() {
    const std::string front = Split().FocusedTab(Members());
    selected_ = front;
    if (front.empty()) return;
    picked_.clear();
    if (!project_.empty()) folder_ = project_;
}

const TabSplit& HostModel::Split() const {
    static const TabSplit kNone;
    const auto found = splits_.find(project_);
    return found == splits_.end() ? kNone : found->second;
}

std::string HostModel::ProjectOf(const SessionInfo& session) const {
    for (const std::string& folder : folders_)
        if (SameIgnoringCase(folder, session.cwd)) return folder;
    return {};
}

TabSplit::Members HostModel::MembersOf(const std::string& project) const {
    TabSplit::Members members;
    for (const auto& [id, session] : Order())
        if (ProjectOf(*session) == project) members.push_back(id);
    return members;
}

const AccountUsage* HostModel::Account(const std::string& agent) const {
    const auto found = accounts_.find(agent);
    return found == accounts_.end() ? nullptr : &found->second;
}

std::string HostModel::AgentName(const std::string& agent) const {
    if (agents_)
        for (const AgentInfo& one : *agents_)
            if (one.id == agent) return one.name;
    return agent;
}

void HostModel::Refused(const std::string& words, std::optional<int64_t> request) {
    // The part that waits for the launch this refuses waits no more.
    if (request)
        for (auto& [project, split] : splits_) split.StopWaiting(*request);
    // The window already says that it is an older one.
    if (words == "malformed message" && protocol_ && *protocol_ < kProtocolVersion) return;
    events_.failed(ErrorWordsFor(words, Where()));
}

void HostModel::Compare(const Json& welcome) {
    otherHost_.reset();
    isOld_ = false;
    const std::string release = welcome.value("release", std::string());
    if (const auto match = MatchOfProtocol(welcome.value("version", 0), kProtocolVersion); match != HostMatch::Same) {
        otherHost_ = HostMatchWords::Of(match, IsLocal() ? std::string() : name_, std::nullopt);
        isOld_ = IsLocal() && match == HostMatch::HostOlder;
        events_.report(ReportedEvent::VersionMismatch(match == HostMatch::HostOlder));
        return;
    }
    if (!IsLocal()) return;
    if (const auto path = HostKeeper::OtherCopy()) {
        otherHost_ = HostMatchWords::OfOtherCopy(*path);
        return;
    }
    const auto own = RevisionOf(ProgramDirectory() / "agenttermd.exe");
    if (!own || welcome.value("revision", std::string()) == *own) return;
    const auto match = MatchOfRelease(release, std::string(channel::kVersion));
    otherHost_ = HostMatchWords::Of(match, {}, release);
    isOld_ = match != HostMatch::HostNewer;
}

void HostModel::ReplaceOldHost() {
    // The host outlives the app, so after an update the one that runs is the one before. It is
    // replaced as soon as that ends nobody's session; until then the window says so.
    if (!keeper_ || !isOld_ || !sessions_.empty()) return;
    Log("the host that runs is not this app's, and is replaced");
    RestartHost();
}

void HostModel::RestartHost() {
    if (!keeper_) return;
    otherHost_.reset();
    isOld_ = false;
    keeper_->Stop();
    // One that is not there is started now, not when the next try is due.
    TryAgain();
    events_.changed();
}

void HostModel::Attached(const Json& body) {
    const auto info = body.at("_0").get<SessionInfo>();
    if (!Find(info.LayoutId())) sessions_.push_back(info), order_.reset();
    OpenTerminal& open = Open(info);
    open.isAttached = true;
    if (info.size != open.terminal.Size()) open.terminal.Resize(info.size, cellWidth_, cellHeight_);
    const auto request = Optional<int64_t>(body, "request");
    if (!request) return;
    for (auto& [project, split] : splits_) split.Launched(*request, info.LayoutId());
    if (launched_.erase(*request) == 0) return;
    // Started by this window: it is looked at.
    open.asked = open.fitting = info.size;
    if (const SessionInfo* session = Find(info.LayoutId())) {
        tabs_.Sync([this] {
            std::vector<std::string> live;
            for (const SessionInfo& one : sessions_) live.push_back(one.LayoutId());
            return live;
        }(), IsSessionTab);
        order_.reset();
        Select(*session);
    }
}

void HostModel::Output(SessionId id, const Bytes& data) {
    OpenTerminal* open = OpenOf(id);
    if (!open) return;
    if (std::exchange(open->startsOver, false)) open->terminal.Reset();
    open->terminal.Feed(data);
    if (looks_.scrollback > kLinesOfHost && !open->terminal.IsAlternate()) open->linesAbove = open->terminal.LinesAbove();
    open->fedAt = GetTickCount64();
    open->isPacked = false;
    if (open->have) *open->have += int64_t(data.size());
    const Bytes replies = open->terminal.TakeReplies();
    const auto copied = open->terminal.TakeCopied();
    if (!open->isReplaying) {
        if (!replies.empty()) link_->SendInput(id, replies);
        if (copied) events_.copied(*copied);
    }
    if (std::find(onShow_.begin(), onShow_.end(), open->layoutId) != onShow_.end()) events_.changed();
}

const SessionInfo* HostModel::Find(const std::string& layoutId) const {
    const auto& order = Order();
    const auto found = std::find_if(order.begin(), order.end(), [&](const auto& one) { return one.first == layoutId; });
    return found == order.end() ? nullptr : found->second;
}

const SessionInfo* HostModel::Find(SessionId id) const {
    const auto found = std::find_if(sessions_.begin(), sessions_.end(), [id](const SessionInfo& session) { return session.id == id; });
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

void HostModel::Follow(const std::string& layoutId, TermSize size, int cellWidth, int cellHeight) {
    size = size.Clamped();
    cellWidth_ = cellWidth, cellHeight_ = cellHeight;
    if (layoutId == selected_ || layoutId.empty()) grid_ = size;
    const SessionInfo* session = Find(layoutId);
    if (!session || state_ != HostLink::State::Connected) return;
    OpenTerminal& open = Open(*session);
    open.seenAt = GetTickCount64();
    if (std::exchange(open.fitting, size) != size) open.fittingSince = open.seenAt;
    if (std::exchange(open.keepsFewLines, false)) {
        // What is behind a program that has the whole screen is not counted.
        const bool isFull = open.terminal.IsAlternate() || open.terminal.LinesAbove() >= kLinesOutOfSight;
        open.terminal.KeepLines(looks_.scrollback);
        // The host may have some that are not here: they are asked for, over what is shown.
        if (isFull) open.have.reset(), open.isAttached = false;
    }
    if (!open.isAttached) {
        open.isAttached = true;
        open.asked = size;
        Json body = {{"session", open.id}, {"size", size}};
        SetOptional(body, "have", open.have);
        Send("attach", body);
    }
}

bool HostModel::HasSizesToTell() const {
    return state_ == HostLink::State::Connected && std::any_of(terminals_.begin(), terminals_.end(), [](const auto& one) { return one.second->isAttached && one.second->asked != one.second->fitting; });
}

bool HostModel::TellSizes(uint64_t stayed) {
    if (state_ != HostLink::State::Connected) return false;
    const uint64_t now = GetTickCount64();
    // A timer may come a tick early.
    constexpr uint64_t kTick = 16;
    bool isLeft = false;
    for (auto& [layoutId, open] : terminals_) {
        if (!open->isAttached || open->asked == open->fitting) continue;
        if (now - open->fittingSince + kTick < stayed) {
            isLeft = true;
            continue;
        }
        open->asked = open->fitting;
        Send("resize", {{"session", open->id}, {"size", open->fitting}});
    }
    return isLeft;
}

void HostModel::TellFocus(bool hasKeyboard) {
    for (auto& [layoutId, open] : terminals_) {
        const bool isFocused = hasKeyboard && layoutId == selected_;
        if (!open->terminal.IsOn(1004)) open->isToldFocused = false;
        else if (!open->isReplaying && state_ == HostLink::State::Connected && std::exchange(open->isToldFocused, isFocused) != isFocused) TypeTo(*open, open->terminal.EncodeFocus(isFocused));
    }
}

void HostModel::Rest(bool isShown) {
    static const uint64_t kKept = uint64_t(1000 * std::max(0.1, std::atof(Variable("AGENTTERM_KEPT_OUT_OF_SIGHT").value_or("300").c_str())));
    constexpr uint64_t kQuiet = 1500;
    const uint64_t now = GetTickCount64();
    for (auto& [layoutId, open] : terminals_) {
        if (isShown && std::find(onShow_.begin(), onShow_.end(), layoutId) != onShow_.end()) open->seenAt = now;
        // One left scrolled up stays where it was being read, and one with lines the host no longer
        // has keeps them.
        if (!open->keepsFewLines && open->linesAbove <= kLinesOfHost && now - open->seenAt >= kKept && !open->isReplaying && open->terminal.IsAtBottom() && state_ == HostLink::State::Connected) {
            open->keepsFewLines = true;
            open->isPacked = false;
            open->terminal.KeepLines(kLinesOutOfSight);
        }
        if (!open->isPacked && now - open->fedAt >= kQuiet) open->isPacked = true, open->terminal.Compress();
    }
}

std::vector<const SessionInfo*> HostModel::Tabs() const {
    std::vector<const SessionInfo*> tabs;
    for (const auto& [id, session] : Order()) tabs.push_back(session);
    return tabs;
}

const std::vector<std::pair<std::string, const SessionInfo*>>& HostModel::Order() const {
    if (order_) return *order_;
    std::map<std::string, const SessionInfo*> left;
    for (const SessionInfo& session : sessions_) left.emplace(session.LayoutId(), &session);
    order_.emplace();
    for (const std::string& id : tabs_.Order())
        if (auto one = left.extract(id)) order_->emplace_back(id, one.mapped());
    // One that just started is not in the layout yet.
    for (const SessionInfo& session : sessions_)
        if (auto one = left.extract(session.LayoutId())) order_->emplace_back(one.key(), &session);
    return *order_;
}

std::vector<const SessionInfo*> HostModel::TabsIn(const std::string& project) const {
    std::vector<const SessionInfo*> tabs = Tabs();
    std::erase_if(tabs, [&](const SessionInfo* session) { return ProjectOf(*session) != project; });
    return tabs;
}

void HostModel::Select(const SessionInfo& session) {
    const std::string id = session.LayoutId();
    project_ = ProjectOf(session);
    splits_[project_].Place(id, Members());
    AdoptFront();
    SeeFront();
    events_.arranged();
    events_.changed();
}

void HostModel::SelectFolder(const std::string& path) {
    project_ = path;
    AdoptFront();
    folder_ = path;
    picked_ = path;
    SeeFront();
    events_.changed();
}

void HostModel::SelectBeside(int by) {
    const auto members = Members();
    if (members.empty()) return;
    const int count = int(members.size());
    const int at = int(std::find(members.begin(), members.end(), selected_) - members.begin()) % count;
    if (const SessionInfo* session = Find(members[size_t(((at + by) % count + count) % count)])) Select(*session);
}

void HostModel::FocusPart(SplitPart part) {
    if (!Split().Has(part, Members())) return;
    splits_[project_].Focus(part);
    AdoptFront();
    SeeFront();
    events_.arranged();
    events_.changed();
}

void HostModel::TogglePart(SplitPart part) {
    const auto members = Members();
    TabSplit split = Split();
    if (split.Has(part, members)) {
        split.TurnOff(part);
    } else if (split.TurnOn(part, members, request_ + 1).empty()) {
        if (!CanStart()) return;
        splits_[project_] = split;
        return Launch(nullptr);
    }
    splits_[project_] = split;
    AdoptFront();
    SeeFront();
    events_.arranged();
    events_.changed();
}

void HostModel::ShowIn(const std::string& layoutId, SplitPart part) {
    TabSplit split = Split();
    const auto members = Members();
    if (std::find(members.begin(), members.end(), layoutId) == members.end()) return;
    if (!split.Show(layoutId, part, members)) return events_.failed(kLeftKeepsIt);
    splits_[project_] = split;
    AdoptFront();
    SeeFront();
    events_.arranged();
    events_.changed();
}

void HostModel::SetAcross(double share) { splits_[project_].SetAcross(share), events_.changed(); }
void HostModel::SetDown(double share) { splits_[project_].SetDown(share), events_.changed(); }

void HostModel::SetLooks(const Preferences& looks) {
    looks_ = looks;
    for (auto& [id, open] : terminals_) {
        open->terminal.SetLooks(looks.cursor, looks.cursorBlinks);
        if (!open->keepsFewLines) open->terminal.KeepLines(looks.scrollback);
    }
}

bool HostModel::CanStart() {
    if (state_ == HostLink::State::Connected) return true;
    events_.failed("Nothing was started: AgentTerm is not connected to the host on " + (IsLocal() ? std::string("this PC") : name_) + ". Start it again once it is connected; the window says why it is not.");
    return false;
}

void HostModel::Launch(const AgentInfo* agent) {
    if (!CanStart()) return;
    CreateRequest request;
    if (agent) request.command = agent->id, request.title = agent->name;
    events_.report(ReportedEvent::AgentStarted(agent ? std::optional(agent->id) : std::nullopt));
    request.cwd = folder_;
    request.size = grid_;
    request.requestId = ++request_;
    launched_.insert(request_);
    SendUnnamed("create", request);
}

void HostModel::LaunchTyped(const std::string& title, const std::string& command) {
    if (!CanStart()) return;
    CreateRequest request;
    if (IsLocal()) request.cwd = HomeDirectory();
    request.title = title, request.typed = command, request.size = grid_;
    request.requestId = ++request_;
    launched_.insert(request_);
    SendUnnamed("create", request);
}

void HostModel::End(const SessionInfo& session) { Send("kill", {{"session", session.id}}); }

void HostModel::Type(const Bytes& data) {
    if (const OpenTerminal* open = Shown()) TypeTo(*open, data);
}

void HostModel::TypeTo(const OpenTerminal& open, const Bytes& data) {
    if (data.empty()) return;
    if (state_ == HostLink::State::Connected) return link_->SendInput(open.id, data);
    // Kept, they would reach the program later and out of turn. Said once each time it is lost.
    if (std::exchange(saidKeysDropped_, true)) return;
    events_.failed("Not sent: " + (IsLocal() ? std::string("The host") : name_) + " is not connected, and keys typed in its terminals are dropped, not sent later. Type them again once it is back.");
}

void HostModel::TakeControl(const std::string& layoutId) {
    if (const OpenTerminal* open = ShownIn(layoutId)) Send("takeControl", {{"session", open->id}, {"size", open->fitting}});
}

void HostModel::SeeFront() {
    const SessionInfo* front = Selected();
    if (!isLookedAt_ || !front) return;
    notices_.RemoveOf(front->id);
    if (!front->state || front->state->kind == AgentState::Kind::Working) return;
    const std::pair<SessionId, std::optional<AgentState>> now{front->id, front->state};
    if (front->unseen != true && seen_ == now) return;
    seen_ = now;
    Send("noticeSeen", {{"session", front->id}, {"state", *front->state}});
}

void HostModel::DismissNotice(uint64_t id) {
    notices_.Remove(id);
    Send("handleNotice", {{"id", id}, {"how", "dismissed"}});
    events_.changed();
}

void HostModel::RefreshAccounts() { Send("accountUsage", {{"refresh", true}}); }

void HostModel::AskForSetup() { Send("agentSetupStatus"); }

void HostModel::RunSetup(const std::optional<std::string>& agent, bool isRemoval) {
    Json body = {{"remove", isRemoval}};
    SetOptional(body, "agent", agent);
    Send("runAgentSetup", body);
}

void HostModel::Pin(const SessionInfo& session, bool isPinned) {
    tabs_.SetPinned(session.LayoutId(), isPinned);
    order_.reset();
    SendUnnamed("setTabLayout", tabs_);
    events_.changed();
}

void HostModel::MoveTab(const std::string& id, const std::optional<std::string>& before) {
    if (before == id) return;
    TabLayout moved = tabs_;
    moved.MoveBefore(id, before);
    Arrange(moved);
}

void HostModel::MoveTabAfter(const std::string& id, const std::string& target) {
    TabLayout moved = tabs_;
    moved.MoveAfter(id, target);
    Arrange(moved);
}

void HostModel::Arrange(const TabLayout& tabs) {
    if (tabs == tabs_) return;
    KeepShown();
    tabs_ = tabs;
    order_.reset();
    SendUnnamed("setTabLayout", tabs_);
    events_.changed();
}

void HostModel::AddFolder(const std::string& path, bool isChosen) {
    if (isChosen) adding_ = path;
    Send("addFolder", {{"path", path}});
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
    isLooking_ = true;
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

void HostModel::SayActive(bool isActive) {
    if (std::exchange(isActive_, isActive) == isActive) return;
    // Another computer is not told: this one is not it.
    if (IsLocal() && state_ == HostLink::State::Connected) SendUnnamed("appInFront", isActive);
}

void HostModel::SetLookedAt(bool isLookedAt) {
    if (std::exchange(isLookedAt_, isLookedAt) == isLookedAt) return;
    if (isLookedAt) SeeFront();
}

void HostModel::SayUsed() {
    if (std::exchange(saysInUse_, true)) return;
    Send("used");
}

void HostModel::Answer(SessionId session, const AgentState& state, const std::string& text) { Send("answer", {{"session", session}, {"to", state}, {"text", text}}); }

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
