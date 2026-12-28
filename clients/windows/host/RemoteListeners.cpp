#include "RemoteListeners.h"

#include <algorithm>
#include <set>

#include "Files.h"
#include "Firewall.h"
#include "Log.h"

namespace agentterm {

namespace {
constexpr auto kLookEvery = std::chrono::seconds(15);
}

RemoteListeners::RemoteListeners(Loop& loop, std::filesystem::path file, Events events) : loop_(loop), file_(std::move(file)), events_(std::move(events)) {}

std::optional<std::filesystem::path> RemoteListeners::Load() {
    const auto text = ReadText(file_);
    if (!text) return std::nullopt;
    try {
        for (const auto& [name, isOn] : Json::parse(*text).get<std::map<std::string, bool>>())
            if (const auto way = WayOf(name)) choices_[*way] = isOn;
        return std::nullopt;
    } catch (const std::exception&) {
        return SetAside(file_);
    }
}

bool RemoteListeners::IsOn(RemoteWay way) const {
    // Every way until the user says otherwise: only who has a code or was paired gets an answer,
    // and all of it is sealed.
    const auto found = choices_.find(way);
    return found == choices_.end() || found->second;
}

RemoteListeners::Look RemoteListeners::LookNow() {
    return {FindAddresses(), AreAddressesGiven() || firewall::IsAllowed((ProgramDirectory() / "agenttermd.exe").wstring())};
}

void RemoteListeners::Start(uint16_t port) {
    port_ = port;
    const auto look = [this] {
        const Look now = LookNow();
        loop_.Post([this, now] {
            const bool isChanged = now.addresses != last_ || now.isAllowed != wasAllowed_;
            Sync(now);
            // A device learns while it is connected where else it finds this PC: later it may be out of reach.
            if (isChanged) Tell();
        });
    };
    looking_.Post(look);
    looking_.Every(kLookEvery, look);
}

void RemoteListeners::Stop() {
    isStopped_ = true;
    listeners_.clear();
}

void RemoteListeners::Set(RemoteWay way, bool isOn) {
    choices_[way] = isOn;
    Json json = Json::object();
    for (const auto& [one, chosen] : choices_) json[WayId(one)] = chosen;
    if (!WriteText(file_, Dump(json))) Log("which ways to listen could not be saved");
    if (!isOn) {
        // At once, not at the next look.
        std::vector<std::string> own;
        for (const auto& [address, listening] : listeners_)
            if (listening.way == way) own.push_back(address);
        for (const std::string& address : own) StopListening(address);
        events_.turnedOff(way);
    }
    Tell();
}

void RemoteListeners::Tell() {
    looking_.Post([this] {
        const Look now = LookNow();
        RemoteWayState local;
        local.way = RemoteWay::Local;
        const auto& own = now.addresses.at(RemoteWay::Local);
        local.readiness = own.empty() ? "notConnected" : "ready";
        if (!own.empty()) local.host = own.front();
        std::vector<RemoteWayState> states{local, AskTailscale(now.addresses)};
        loop_.Post([this, now, states]() mutable {
            Sync(now);
            std::set<RemoteWay> listened;
            for (const auto& [address, listening] : listeners_) listened.insert(listening.way);
            std::vector<Route> routes;
            for (RemoteWayState& state : states) {
                state.on = IsOn(state.way);
                if (!state.host || !listened.contains(state.way)) continue;
                routes.push_back({state.way, *state.host});
                // Its name stays when the router gives it another address.
                if (state.way == RemoteWay::Local && !AreAddressesGiven()) routes.push_back({state.way, LocalName()});
            }
            events_.told(states, routes);
        });
    });
}

void RemoteListeners::StopListening(const std::string& address) {
    listeners_.erase(address);
    Recover(address);
}

void RemoteListeners::Sync(const Look& look) {
    if (isStopped_) return;
    last_ = look.addresses;
    wasAllowed_ = look.isAllowed;
    std::map<std::string, RemoteWay> wanted;
    if (look.isAllowed)
        for (const RemoteWay way : kRemoteWays)
            if (IsOn(way))
                for (const std::string& address : look.addresses.at(way)) wanted[address] = way;
    std::vector<std::string> gone;
    for (const auto& [address, listening] : listeners_) {
        const auto found = wanted.find(address);
        // One that ended by itself is tried again.
        if (found == wanted.end() || found->second != listening.way || listening.listener->HasFailed()) gone.push_back(address);
    }
    for (const std::string& address : gone) StopListening(address);
    std::vector<std::string> over;
    for (const auto& [address, failure] : failures_)
        if (!wanted.contains(address)) over.push_back(address);
    for (const std::string& address : over) Recover(address);

    for (const auto& [address, way] : wanted) {
        if (listeners_.contains(address)) continue;
        std::string problem;
        auto listener = Listener::Listen(address, port_, [this, way = way](SOCKET socket) { events_.accept(socket, way); }, problem);
        if (listener) {
            listeners_[address] = {std::move(listener), way};
            Recover(address);
        } else if (!failures_.contains(address)) {
            // Said once, not at every try.
            const PartFailure failure = PartFailure::Make("listener", way == RemoteWay::Tailscale ? address : WayName(way) + " " + address, problem);
            failures_[address] = failure.id;
            events_.failed(failure);
        }
    }
}

void RemoteListeners::Recover(const std::string& address) {
    const auto found = failures_.find(address);
    if (found == failures_.end()) return;
    const std::string id = found->second;
    failures_.erase(found);
    events_.recovered(id);
}

}
