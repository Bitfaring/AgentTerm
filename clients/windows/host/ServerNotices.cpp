#include <algorithm>

#include "Files.h"
#include "Log.h"
#include "Server.h"

namespace agentterm {

namespace {
/// An agent's notice waits before it is a notification: one the user acted on meanwhile is not shown.
/// A test's wait is shorter.
std::chrono::milliseconds AlertDelay() {
    const auto own = Variable("AGENTTERM_GRACE_SECONDS");
    return std::chrono::milliseconds(own ? int(std::max(0.0, std::atof(own->c_str())) * 1000) : 10'000);
}
}

std::optional<std::string> Server::NoticeKey(const Client& client) const {
    if (!client.kind || !client.identity) return std::nullopt;
    return client.identity->device.value_or("local");
}

std::set<std::string> Server::PresentDevices() const {
    std::set<std::string> present;
    for (const auto& [id, client] : clients_)
        if (client.IsDevice() && !client.IsAway()) present.insert(*client.identity->device);
    return present;
}

void Server::UpdateNotices() {
    const auto update = notices_.Look(Infos(), Now());
    for (const Notice& notice : update.made) TellEveryone(notice);
    TellHandled(update.handled);
}

void Server::TellEveryone(const Notice& notice) {
    for (auto& [id, client] : clients_)
        if (NoticeKey(client)) Send(client, Message::Of("notice", notice));
    if (!notice.Alerts()) return;
    if (notice.failure) return Alert(notice.id);
    loop_.After(AlertDelay(), [this, id = notice.id] { Alert(id); });
}

void Server::Alert(uint64_t id) {
    const auto notice = notices_.Pending(id);
    if (!notice) return;
    const NoticeCenter::Saving saving(notices_);
    notices_.BecameDue(id);
    std::set<std::string> reached;
    for (auto& [one, client] : clients_) {
        const auto key = NoticeKey(client);
        if (!key || client.IsAway() || reached.contains(*key)) continue;
        Send(client, {"noticeAlert", {{"id", id}, {"notice", *notice}}});
        reached.insert(*key);
    }
    for (const std::string& key : reached) notices_.Told(id, key, false);
    // Only that way for one that is away, so that it is not shown twice.
    const auto present = PresentDevices();
    for (const std::string& device : push_.Devices()) {
        if (present.contains(device)) continue;
        const auto push = push_.Of(*notice, device);
        if (!push) continue;
        notices_.Told(id, device, true);
        SendPush(*push);
    }
}

void Server::TellUntold(Client& client) {
    const auto key = NoticeKey(client);
    if (!key) return;
    const NoticeCenter::Saving saving(notices_);
    for (const Notice& notice : notices_.Untold(*key)) {
        Send(client, {"noticeAlert", {{"id", notice.id}, {"notice", notice}}});
        notices_.Told(notice.id, *key, false);
    }
}

void Server::TellHandled(const std::vector<Notice>& handled) {
    for (const Notice& notice : handled) {
        for (auto& [id, client] : clients_)
            if (NoticeKey(client)) Send(client, {"noticeHandled", {{"id", notice.id}, {"handled", {{"at", notice.handled->at}, {"how", notice.handled->how}}}}});
        const auto present = PresentDevices();
        for (const std::string& device : notices_.PushedTo(notice.id)) {
            if (present.contains(device)) continue;
            if (const auto push = push_.TakingBack(notice.id, device)) SendPush(*push);
        }
    }
}

void Server::Seen(const Client& client, SessionId id, const AgentState& named) {
    Session* session = FindSession(id);
    // Only what the agent still says: what it said before is gone from every device already.
    if (!session || !session->info.state || !session->info.state->IsNamedBy(named)) return;
    // As the agent said it: an app from before 2.0 names less of it.
    const AgentState state = *session->info.state;
    noticesSeen_[id] = state;
    // Shown on one device is shown: no longer unseen on any.
    if (state.kind == AgentState::Kind::Done && session->info.unseen == true) {
        session->info.unseen.reset();
        BroadcastSessions();
    }
    Broadcast({"noticeSeen", {{"session", id}, {"state", state}}}, &client);
    TellHandled(notices_.Handle(id, state, "opened", Now()));
}

void Server::SendPush(const PushCenter::Push& push) {
    push_.Send(push, [this, device = push.device](const std::string& reason, bool isForgotten) {
        const auto devices = registry_.Devices({});
        const auto found = std::find_if(devices.begin(), devices.end(), [&](const DeviceInfo& one) { return one.id == device; });
        PartFailure failure = PartFailure::Make("push", found == devices.end() ? "a device" : found->name,
            "The relay said: " + reason + "." + (isForgotten ? " It is no longer told through Apple until its app connects again." : ""));
        // One for the device, the newest: not one for each notification the relay did not take.
        const bool isSaid = std::erase_if(failures_, [&](const PartFailure& one) { return one.part == "push" && one.name == failure.name; }) > 0;
        if (!isSaid) return Report(failure);
        failures_.push_back(failure);
        failure_log::Write(failures_);
        BroadcastFailures();
    });
}

void Server::TellPushState(const std::string& device, const Json& state) {
    for (auto& [id, client] : clients_)
        if (client.IsDevice() && client.identity->device == device) Send(client, Message::Of("pushState", state));
}

}
