#include "NoticeCenter.h"

#include <algorithm>

#include "Files.h"
#include "Log.h"

namespace agentterm {

bool Notice::IsHow(const std::string& how) { return how == "answered" || how == "opened" || how == "dismissed" || how == "movedOn"; }

void to_json(Json& json, const Notice& value) {
    json = {{"id", value.id}, {"at", value.at}, {"name", value.name}, {"folder", value.folder}};
    if (value.state) json["kind"] = {{"agent", {{"_0", *value.state}}}};
    if (value.failure) json["kind"] = {{"failure", {{"_0", *value.failure}}}};
    SetOptional(json, "session", value.session);
    if (value.handled) json["handled"] = {{"at", value.handled->at}, {"how", value.handled->how}};
}

void from_json(const Json& json, Notice& value) {
    json.at("id").get_to(value.id);
    json.at("at").get_to(value.at);
    json.at("name").get_to(value.name);
    json.at("folder").get_to(value.folder);
    value.session = Optional<SessionId>(json, "session");
    const Json& kind = json.at("kind");
    if (const auto agent = kind.find("agent"); agent != kind.end()) value.state = agent->at("_0").get<AgentState>();
    else value.failure = kind.at("failure").at("_0").get<PartFailure>();
    if (const auto handled = Optional<Json>(json, "handled")) value.handled = {handled->at("at"), handled->at("how")};
}

NoticeCenter::NoticeCenter(std::filesystem::path file) : file_(std::move(file)) {
    const auto text = ReadText(file_);
    if (!text) return;
    try {
        const Json saved = Json::parse(*text);
        saved.at("log").get_to(log_);
        saved.at("nextID").get_to(next_);
        saved.at("told").get_to(told_);
        saved.at("pushed").get_to(pushed_);
        saved.at("due").get_to(due_);
    } catch (const std::exception&) {
        log_.clear();
        SetAside(file_);
        Log("the notices could not be read, and were put aside");
    }
    // A host that starts again has none of the sessions of the last one: what they were told of is over.
    for (Notice& notice : log_)
        if (!notice.handled && notice.state) notice.handled = {Now(), "movedOn"};
}

NoticeCenter::Update NoticeCenter::Look(const std::vector<SessionInfo>& sessions, double now) {
    const auto stateOf = [&](SessionId id) -> std::optional<AgentState> {
        const auto found = std::find_if(sessions.begin(), sessions.end(), [&](const SessionInfo& one) { return one.id == id; });
        return found == sessions.end() ? std::nullopt : found->state;
    };
    Update update;
    for (size_t index = 0; index < log_.size(); ++index) {
        Notice& notice = log_[index];
        if (notice.handled || !notice.session || !notice.state || stateOf(*notice.session) == notice.state) continue;
        notice.handled = {now, "movedOn"};
        update.handled.push_back(notice);
    }
    for (const SessionInfo& session : sessions) {
        // Working again, or not known: what it says next is new.
        if (!session.state || session.state->kind == AgentState::Kind::Working) {
            states_.erase(session.id);
            continue;
        }
        if (const auto told = states_.find(session.id); told != states_.end() && told->second == *session.state) continue;
        states_[session.id] = *session.state;
        // The user's own doing.
        if (session.state->IsInterrupted()) continue;
        Notice notice{.id = next_++, .at = now, .session = session.id, .name = session.DisplayName(), .folder = session.cwd, .state = session.state};
        log_.push_back(notice);
        update.made.push_back(std::move(notice));
    }
    std::erase_if(states_, [&](const auto& one) { return !stateOf(one.first); });
    if (!update.made.empty() || !update.handled.empty()) {
        Prune(now);
        Save();
    }
    return update;
}

Notice NoticeCenter::Report(const PartFailure& failure, double now) {
    Notice notice{.id = next_++, .at = failure.at, .name = failure.name.value_or(""), .failure = failure};
    log_.push_back(notice);
    Prune(now);
    Save();
    return notice;
}

std::optional<Notice> NoticeCenter::HandleAt(size_t index, const std::string& how, double now) {
    log_[index].handled = {now, how};
    Save();
    return log_[index];
}

std::optional<Notice> NoticeCenter::Handle(uint64_t id, const std::string& how, double now) {
    for (size_t index = 0; index < log_.size(); ++index)
        if (log_[index].id == id && !log_[index].handled) return HandleAt(index, how, now);
    return std::nullopt;
}

std::vector<Notice> NoticeCenter::Handle(SessionId session, const AgentState& state, const std::string& how, double now) {
    std::vector<Notice> handled;
    const Saving saving(*this);
    for (size_t index = 0; index < log_.size(); ++index)
        if (!log_[index].handled && log_[index].session == session && log_[index].state == state) handled.push_back(*HandleAt(index, how, now));
    return handled;
}

std::vector<Notice> NoticeCenter::HandleFailure(const std::string& failure, double now) {
    std::vector<Notice> handled;
    const Saving saving(*this);
    for (size_t index = 0; index < log_.size(); ++index)
        if (!log_[index].handled && log_[index].failure && log_[index].failure->id == failure) handled.push_back(*HandleAt(index, "dismissed", now));
    return handled;
}

std::optional<Notice> NoticeCenter::Pending(uint64_t id) const {
    const auto found = std::find_if(log_.begin(), log_.end(), [&](const Notice& one) { return one.id == id && !one.handled; });
    return found == log_.end() ? std::nullopt : std::optional(*found);
}

void NoticeCenter::BecameDue(uint64_t id) {
    due_.insert(id);
    Save();
}

std::vector<Notice> NoticeCenter::Untold(const std::string& device) const {
    const auto known = told_.find(device);
    std::vector<Notice> untold;
    for (const Notice& notice : log_)
        if (due_.contains(notice.id) && !notice.handled && (known == told_.end() || !known->second.contains(notice.id))) untold.push_back(notice);
    return untold;
}

void NoticeCenter::Told(uint64_t id, const std::string& device, bool isThroughApple) {
    told_[device].insert(id);
    if (isThroughApple) pushed_[device].insert(id);
    Save();
}

std::vector<std::string> NoticeCenter::PushedTo(uint64_t id) const {
    std::vector<std::string> devices;
    for (const auto& [device, ids] : pushed_)
        if (ids.contains(id)) devices.push_back(device);
    return devices;
}

void NoticeCenter::Forget(const std::string& device) {
    if (told_.erase(device) + pushed_.erase(device) > 0) Save();
}

void NoticeCenter::Prune(double now) {
    std::erase_if(log_, [&](const Notice& notice) { return notice.at < now - kKept; });
    std::set<uint64_t> left;
    for (const Notice& notice : log_) left.insert(notice.id);
    const auto isGone = [&](uint64_t id) { return !left.contains(id); };
    for (auto* devices : {&told_, &pushed_})
        for (auto& [device, ids] : *devices) std::erase_if(ids, isGone);
    std::erase_if(due_, isGone);
}

void NoticeCenter::Save() {
    if (savings_ > 0) return void(isUnsaved_ = true);
    isUnsaved_ = false;
    if (!WriteText(file_, Dump({{"log", log_}, {"nextID", next_}, {"told", told_}, {"pushed", pushed_}, {"due", due_}}))) Log("the notices could not be saved");
}

}
