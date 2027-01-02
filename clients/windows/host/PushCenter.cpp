#include "PushCenter.h"

#include <algorithm>

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "Text.h"

namespace agentterm {

namespace push_notice {

namespace {

/// Sealed and in base64, at most the relay's 3,000 characters.
constexpr size_t kMostBytes = 2200;
constexpr size_t kMostChoices = 9;

void Cut(Json& text, double share, bool isEnd = false) {
    const std::string whole = text;
    const size_t left = size_t(double(Length(whole)) * share);
    text = isEnd ? Suffix(whole, left) : Prefix(whole, left);
}

/// Each round keeps of every text the share that would fit, so none is cut much more than the others.
void Fit(Json& notice) {
    for (int round = 0; round < 8; ++round) {
        const size_t size = Dump(notice).size();
        if (size <= kMostBytes) return;
        const double share = double(kMostBytes) / double(size) * 0.95;
        for (const char* key : {"name", "title", "body"})
            if (notice.contains(key)) Cut(notice[key], share);
        Cut(notice["folder"], share, true);
        if (!notice.contains("state")) continue;
        Json& state = notice["state"];
        if (state.contains("done") && state["done"].contains("said")) Cut(state["done"]["said"], share, true);
        if (state.contains("waitingForPermission")) {
            // Not to be allowed from there once a part of it is cut off.
            Cut(state["waitingForPermission"]["_0"]["text"], share);
            state["waitingForPermission"]["_0"]["choices"] = Json::array();
        }
        if (state.contains("waitingForAnswer")) {
            Cut(state["waitingForAnswer"]["_0"]["text"], share);
            for (Json& choice : state["waitingForAnswer"]["_0"]["choices"]) Cut(choice, share);
        }
    }
}

}

Json Of(const Notice& notice) {
    Json push = {{"id", notice.id}, {"name", Prefix(notice.name, 100)}, {"folder", Suffix(notice.folder, 200)}};
    SetOptional(push, "session", notice.session);
    if (notice.state) {
        AgentState state = *notice.state;
        if (state.said) state.said = Suffix(*state.said, 300);
        state.question.text = Prefix(state.question.text, 500);
        if (state.question.choices.size() > kMostChoices) state.question.choices.resize(kMostChoices);
        for (std::string& choice : state.question.choices) choice = Prefix(choice, 80);
        // A notification does not show what is said of the choices.
        state.question.details.reset();
        push["state"] = state;
        push["stateDigest"] = Digest(*notice.state);
    }
    if (notice.failure) {
        push["title"] = Prefix(notice.failure->Headline(), 200);
        push["body"] = Prefix(notice.failure->Details(), 600);
    }
    Fit(push);
    return push;
}

std::string Digest(const AgentState& state) {
    // Its keys in order, as nlohmann has them too; and, unlike it, a slash is escaped. An app from
    // before 2.0 makes the same of what it knows.
    const std::string text = ReplaceAll(Dump(Json(state.Plain())), "/", "\\/");
    const Key32 hash = Sha256(AsBytes(text));
    return ToHex(ByteView(hash.data(), 16));
}

std::string Identifier(const std::string& mac, uint64_t notice) { return mac + "-" + std::to_string(notice); }

std::string Seal(const Json& notice, const std::string& identifier, const Key32& key, const std::array<uint8_t, 12>& nonce) {
    const std::string plain = Dump(notice);
    return ToBase64(AesGcmSeal(key, nonce, AsBytes(plain), AsBytes(identifier)));
}

}

// ---- The Live Activity

AgentsStatus AgentsStatus::Of(const std::vector<SessionInfo>& sessions, const std::vector<PartFailure>& failures) {
    constexpr size_t kMostNames = 5;
    AgentsStatus status;
    int endedEarly = 0;
    for (const SessionInfo& session : sessions) {
        if (!session.state) continue;
        switch (session.state->kind) {
        case AgentState::Kind::Working: ++status.working; break;
        case AgentState::Kind::Permission: ++status.permission; break;
        case AgentState::Kind::Asking: ++status.asking; break;
        case AgentState::Kind::Done:
            if (session.unseen != true) break;
            if (session.state->stopped) {
                ++endedEarly;
                break;
            }
            ++status.done;
            if (status.doneNames.size() < kMostNames) status.doneNames.push_back(session.DisplayName());
            break;
        }
        if (!session.state->IsWaiting()) continue;
        if (!status.firstWaiting) status.firstWaiting = session.id;
        if (status.waiting.size() < kMostNames) status.waiting.push_back(session.DisplayName());
    }
    status.failed = endedEarly + int(std::count_if(failures.begin(), failures.end(), [](const PartFailure& failure) { return failure.part == "host" || failure.part == "session"; }));
    return status;
}

bool AgentsStatus::IsUrgent(const std::optional<AgentsStatus>& previous) const {
    const AgentsStatus before = previous.value_or(AgentsStatus{});
    const auto set = [](const std::vector<std::string>& names) { return std::set<std::string>(names.begin(), names.end()); };
    const bool waits = permission != before.permission || asking != before.asking || set(waiting) != set(before.waiting) || firstWaiting != before.firstWaiting;
    const auto known = set(before.doneNames);
    const bool isDone = done > before.done || std::any_of(doneNames.begin(), doneNames.end(), [&](const std::string& name) { return !known.contains(name); });
    return waits || isDone || failed > before.failed;
}

void to_json(Json& json, const AgentsStatus& value) {
    json = {{"working", value.working}, {"permission", value.permission}, {"asking", value.asking}, {"done", value.done}, {"failed", value.failed}, {"waiting", value.waiting}, {"doneNames", value.doneNames}};
    SetOptional(json, "firstWaiting", value.firstWaiting);
}

// ---- Registering

void to_json(Json& json, const PushCenter::Target& value) {
    json = {{"token", value.token}, {"key", value.key}, {"mac", value.mac}, {"ticket", value.ticket}, {"expires", value.expires}, {"activityStarted", value.isActivityStarted}};
    SetOptional(json, "activity", value.activity);
    SetOptional(json, "activityStart", value.activityStart);
}

void from_json(const Json& json, PushCenter::Target& value) {
    json.at("token").get_to(value.token);
    json.at("key").get_to(value.key);
    json.at("mac").get_to(value.mac);
    json.at("ticket").get_to(value.ticket);
    json.at("expires").get_to(value.expires);
    value.isActivityStarted = json.value("activityStarted", false);
    value.activity = Optional<std::string>(json, "activity");
    value.activityStart = Optional<std::string>(json, "activityStart");
}

namespace {

std::optional<Key32> KeyIn(const std::string& base64) {
    const auto bytes = FromBase64(base64);
    if (!bytes || bytes->size() != 32) return std::nullopt;
    Key32 key;
    std::copy(bytes->begin(), bytes->end(), key.begin());
    return key;
}

std::string Reason(const HttpAnswer& answer) {
    if (answer.status == 0) return answer.body;
    const auto said = ParseJson(answer.body);
    const std::string status = "HTTP " + std::to_string(answer.status);
    if (said && said->is_object() && said->contains("reason") && (*said)["reason"].is_string()) return (*said)["reason"].get<std::string>() + " (" + status + ")";
    return status;
}

Json UnavailableState(const std::string& reason) { return {{"unavailable", {{"reason", reason}}}}; }
Json OnState() { return {{"on", Json::object()}}; }
Json OffState() { return {{"off", Json::object()}}; }

std::string RegistrationFailed(const std::string& reason) { return "The push relay could not be reached: " + reason + ". Notifications come only while the app runs."; }

}

PushCenter::PushCenter(std::optional<std::string> relay, std::filesystem::path file, Post post) : relay_(std::move(relay)), file_(std::move(file)), post_(std::move(post)) {
    const auto text = ReadText(file_);
    if (!text) return;
    try {
        Json::parse(*text).get_to(targets_);
    } catch (const std::exception&) {
        // Each device registers again when it connects.
        targets_.clear();
        Log("the devices told through Apple could not be read");
    }
}

std::optional<std::string> PushCenter::RelayOfThisBuild() {
    if constexpr (channel::kIsRelease) {
        // One with a state folder of its own is a trial or a test: nothing of it leaves this PC.
        if (Variable("AGENTTERM_STATE_DIR")) return std::nullopt;
        return channel::kRelay;
    } else {
        // On this PC only: nothing of a development build leaves it.
        const auto own = Variable("AGENTTERM_PUSH_RELAY");
        return own && own->starts_with("http://127.0.0.1:") ? own : std::nullopt;
    }
}

std::string PushCenter::Unavailable() const { return channel::kIsRelease ? "This PC's host has no push relay set up." : "This build has no push: it comes only with the released app."; }

Json PushCenter::StateOf(const std::string& device) const {
    if (!targets_.contains(device)) return OffState();
    return relay_ ? OnState() : UnavailableState(Unavailable());
}

void PushCenter::Register(const Json& registration, const std::string& device, std::function<void(Json state)> done) {
    if (!relay_) return done(UnavailableState(Unavailable()));
    Target target;
    try {
        target.token = ToLower(registration.at("token").get<std::string>());
        registration.at("key").get_to(target.key);
        registration.at("mac").get_to(target.mac);
    } catch (const std::exception&) {
        target.key.clear();
    }
    if (!KeyIn(target.key) || target.mac.empty()) return done(UnavailableState(RegistrationFailed("the iPhone's key is not one")));
    const uint64_t request = ++requests_;
    asked_[device] = request;
    post_(device, *relay_ + "/v1/register", Dump({{"token", target.token}}), [this, device, request, target, done = std::move(done)](const HttpAnswer& answer) mutable {
        // Taken off, or registered again, while the relay was asked.
        if (const auto asked = asked_.find(device); asked == asked_.end() || asked->second != request) return;
        asked_.erase(device);
        const auto said = ParseJson(answer.body);
        if (answer.status != 200 || !said || !said->is_object() || !said->contains("ticket") || !(*said)["ticket"].is_string() || !said->contains("expires") || !(*said)["expires"].is_number())
            return done(UnavailableState(RegistrationFailed(Reason(answer))));
        target.ticket = (*said)["ticket"];
        target.expires = (*said)["expires"].get<int64_t>();
        targets_[device] = std::move(target);
        Save();
        done(OnState());
    });
}

void PushCenter::Unregister(const std::string& device) {
    asked_.erase(device);
    if (targets_.erase(device) > 0) Save();
}

std::vector<std::string> PushCenter::Devices() const {
    std::vector<std::string> devices;
    for (const auto& [device, target] : targets_) devices.push_back(device);
    return devices;
}

// ---- Telling

std::optional<PushCenter::Push> PushCenter::Request(const Target& target, const std::string& device, const std::string& kind, const Json& fields) const {
    Json body = {{"token", target.token}, {"ticket", target.ticket}, {"expires", target.expires}};
    body.update(fields);
    return Push{device, Dump(body), kind};
}

std::optional<PushCenter::Push> PushCenter::Of(const Notice& notice, const std::string& device) const {
    const auto found = targets_.find(device);
    if (!relay_ || found == targets_.end()) return std::nullopt;
    const auto key = KeyIn(found->second.key);
    if (!key) return std::nullopt;
    const std::string identifier = push_notice::Identifier(found->second.mac, notice.id);
    std::array<uint8_t, 12> nonce;
    const Bytes random = RandomBytes(nonce.size());
    std::copy(random.begin(), random.end(), nonce.begin());
    return Request(found->second, device, "notification", {{"payload", push_notice::Seal(push_notice::Of(notice), identifier, *key, nonce)}, {"collapse", identifier}});
}

std::optional<PushCenter::Push> PushCenter::TakingBack(uint64_t notice, const std::string& device) const {
    const auto found = targets_.find(device);
    if (!relay_ || found == targets_.end()) return std::nullopt;
    return Request(found->second, device, "take back", {{"gone", push_notice::Identifier(found->second.mac, notice)}});
}

void PushCenter::Send(const Push& push, std::function<void(std::string reason, bool isForgotten)> failed) {
    if (!relay_) return;
    // The device's number cut short, and what it is; never what it says.
    Log("push to " + push.device.substr(0, 8) + ": " + push.kind);
    post_(push.device + (push.kind.starts_with("activity") ? " activity" : ""), *relay_ + "/v1/push", push.body, [this, device = push.device, failed = std::move(failed)](const HttpAnswer& answer) {
        if (answer.status == 200) return;
        // A token Apple no longer knows: the device registers again when it comes back.
        const bool isForgotten = answer.status == 410 || answer.status == 401;
        if (isForgotten && targets_.erase(device) > 0) Save();
        failed(Reason(answer), isForgotten);
    });
}

// ---- The Live Activity's tokens

void PushCenter::SetActivity(const std::string& device, const std::optional<std::string>& token, const std::optional<std::string>& start) {
    const auto found = targets_.find(device);
    if (found == targets_.end()) return;
    found->second.activity = token ? std::optional(ToLower(*token)) : std::nullopt;
    found->second.activityStart = start ? std::optional(ToLower(*start)) : std::nullopt;
    // What was started is in `token` now, or gone.
    found->second.isActivityStarted = false;
    Save();
}

std::vector<std::string> PushCenter::ActivityDevices() const {
    std::vector<std::string> devices;
    for (const auto& [device, target] : targets_)
        if (target.activity || target.activityStart) devices.push_back(device);
    return devices;
}

std::optional<PushCenter::Push> PushCenter::ActivityOf(const AgentsStatus& status, bool isEnd, bool isUrgent, const std::string& mac, const std::string& device) {
    const auto found = targets_.find(device);
    if (!relay_ || found == targets_.end()) return std::nullopt;
    Target& target = found->second;
    const auto request = [&](const std::string& token, const std::string& event, bool isAtOnce) {
        return Request(target, device, "activity " + event, {{"activity", {{"token", token}, {"event", event}, {"state", status}, {"mac", mac}, {"urgent", isAtOnce}}}});
    };
    if (target.activity) {
        const std::string token = *target.activity;
        if (isEnd) {
            // The activity is gone with it.
            target.activity.reset();
            Save();
        }
        return request(token, isEnd ? "end" : "update", isUrgent);
    }
    if (!status.IsActive() || !target.activityStart || target.isActivityStarted) return std::nullopt;
    target.isActivityStarted = true;
    Save();
    return request(*target.activityStart, "start", true);
}

void PushCenter::Save() const {
    if (!WriteText(file_, Dump(Json(targets_)))) Log("the devices told through Apple could not be saved");
}

}
