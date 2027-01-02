#include "Server.h"

#include <algorithm>

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "UserPrograms.h"

namespace agentterm {

namespace {
constexpr auto kLookEvery = std::chrono::seconds(6);

/// Nothing where no service is to be asked.
AccountUsageKeeper::Fetch AskingServices(HttpClient& http, HANDLE stopping) {
    if (!account_usage::World::OfThisPc(http, stopping)) return nullptr;
    return [&http, stopping](const std::string& agent) {
        // Anew each time: the user may have moved an agent's folder since.
        const auto world = account_usage::World::OfThisPc(http, stopping);
        return world ? account_usage::Fetch(agent, *world) : std::nullopt;
    };
}
}

Server::Server()
    : home_(HomeDirectory()), registry_(LocalToken(), StateDirectory() / "devices.json"), broken_(CreateEventW(nullptr, TRUE, FALSE, nullptr)),
      notices_(StateDirectory() / "notices.json"),
      awake_(loop_,
          {.sessions = [this] { return Infos(); },
              .changed =
                  [this] {
                      SaveSettings();
                      Broadcast(Message::Of("keepAwake", awake_.IsOn()));
                      Broadcast(Message::Of("keepAwakeOptions", awake_.Options()));
                  },
              .refused = [this](const PartFailure& failure) { Report(failure); },
              .heldAgain =
                  [this](const std::string& id) {
                      // Said in the report that is still there.
                      for (PartFailure& failure : failures_)
                          if (failure.id == id) failure.restarted = true;
                      failure_log::Write(failures_);
                      BroadcastFailures();
                  }}),
      remote_(loop_, StateDirectory() / "remote-ways.json",
          {.accept = [this](SOCKET socket, RemoteWay way) { loop_.Post([this, socket, way] { Accept(socket, way); }); },
              .turnedOff =
                  [this](RemoteWay way) {
                      std::vector<ClientId> gone;
                      for (const auto& [id, client] : clients_)
                          if (client.way == way) gone.push_back(id);
                      for (const ClientId id : gone) Drop(id);
                  },
              .told =
                  [this](const std::vector<RemoteWayState>& states, const std::vector<Route>& routes) {
                      for (auto& [id, client] : clients_) {
                          if (client.IsAdmin()) Send(client, Message::Of("remoteWays", states));
                          if (!client.asksForRoutes || client.routesTold == routes) continue;
                          client.routesTold = routes;
                          Send(client, Message::Of("routes", routes));
                      }
                  },
              .failed = [this](const PartFailure& failure) { Report(failure); },
              .recovered = [this](const std::string& id) { TakeBack(id); }}),
      push_(PushCenter::RelayOfThisBuild(), StateDirectory() / "push.json",
          [this](const std::string& lane, const std::string& url, const std::string& body, std::function<void(HttpAnswer)> done) {
              pushes_[std::hash<std::string>()(lane) % pushes_.size()].Post([this, url, body, done = std::move(done)] {
                  HttpAnswer answer = http_.PostJson(url, body);
                  loop_.Post([done, answer = std::move(answer)] { done(answer); });
              });
          }),
      activity_(loop_, push_,
          {.status = [this] { return AgentsStatus::Of(Infos(), failures_); }, .present = [this] { return PresentDevices(); }, .deliver = [this](const PushCenter::Push& push) { SendPush(push); }}),
      accounts_(loop_, services_, AskingServices(http_, stopping_.Get()), [this] { Broadcast(Message::Of("accountUsage", accounts_.List())); }) {}

Server::~Server() {
    Stop();
}

std::string Server::Start() {
    StartSockets();
    std::string problem;
    // Before anything is read or written: a host that cannot listen there leaves the one that can
    // to its files.
    loopback_ = Listener::Listen("127.0.0.1", LocalPort(), [this](SOCKET socket) { loop_.Post([this, socket] { Accept(socket, std::nullopt); }); }, problem);
    if (!loopback_) return problem;
    port_ = loopback_->Port();
    loop_.Sync([&] {
        // First of all: a host that dies from here on is started again too. A test has no start at
        // login, and says so itself.
        const auto keepRunning = [this] { KeepRunning(login_ ? login_->IsOn() : Variable("AGENTTERM_KEEP_RUNNING").has_value()); };
        login_ = StartAtLogin::OfThisBuild();
        keepRunning();
        // Of a host that died with its sessions: this one has the port now.
        pictures_.Remove();
        if (!NoteStart()) {
            isBroken_ = true;
            watcher_.Stop();
            return;
        }
        std::vector<std::string> aside = LoadSettings();
        const auto kept = [&](const std::string& what, const std::filesystem::path& where) { aside.push_back(what + "\n" + FromPath(where)); };
        if (registry_.WasSetAside()) kept("paired devices", *registry_.WasSetAside());
        if (const auto where = remote_.Load()) kept("the ways to reach this PC", *where);
        for (const std::string& one : aside) {
            const size_t line = one.find('\n');
            Report(PartFailure::Make("savedState", one.substr(0, line), "What it held is kept as " + one.substr(line + 1) + ", to be put back by hand."));
        }
        WatchEvents();
        loop_.Every(kLookEvery, [this] { LookRegularly(); });
        awake_.LookAgainWhenDue();
        remote_.Start(port_);
        keepRunning();
    });
    return {};
}

void Server::Stop() {
    if (!loopback_) return;
    eventsWatch_.reset();
    http_.Stop();
    SetEvent(stopping_.Get());
    loop_.Sync([this] {
        // A stop that was asked for is not a death. Before the clients are let go: an app that sees
        // its connection close looks for the marker to know which of the two it was.
        if (marker_ && !marker_->stopReason) {
            std::error_code ignored;
            std::filesystem::remove(HostMarker::File(port_), ignored);
        }
        marker_.reset();
        remote_.Stop();
        for (auto& [id, client] : clients_) {
            client.connection->Close();
            client.tunnels->CloseAll();
        }
        clients_.clear();
    });
    loopback_.reset();
    // Every program is told at once, and all of them have the same three seconds.
    loop_.Sync([this] {
        for (auto& [id, session] : sessions_) {
            session->isEndAsked = true;
            session->pty->HangUp();
        }
        sessions_.clear();
        pictures_.Remove();
        awake_.LetGo();
    });
    loop_.Stop();
}

bool Server::NoteStart() {
    failures_ = failure_log::Read();
    const auto file = HostMarker::File(port_);
    HostMarker marker;
    if (const auto found = HostMarker::Read(file); found && !found->first.IsRunning()) {
        // It left its marker, so it did not stop as asked, and its sessions ended with it.
        const auto& [before, aliveAt] = *found;
        marker.deaths = before.deaths;
        marker.deaths.push_back(aliveAt);
        std::erase_if(marker.deaths, [](double death) { return Now() - death >= HostMarker::kDeathWindow; });
        PartFailure failure = PartFailure::Make("host", std::nullopt, before.stopReason);
        failure.at = aliveAt;
        failure.ended = before.sessions;
        failure.broken = marker.deaths.size() >= HostMarker::kDeathsThatBreak;
        failure.restarted = !failure.broken;
        failures_.push_back(failure);
        if (failures_.size() > failure_log::kLimit) failures_.erase(failures_.begin());
        failure_log::Write(failures_);
        Log("the host before this one did not stop as asked");
        if (failure.broken) {
            // What is reported is kept, the deaths that were counted are not: the next start, which
            // only the user makes, runs.
            std::error_code ignored;
            std::filesystem::remove(file, ignored);
            return false;
        }
    }
    marker.Write(file);
    marker_ = marker;
    return true;
}

void Server::KeepRunning(bool isOn) {
    if (isOn) watcher_.Start();
    else watcher_.Stop();
}

void Server::LookRegularly() {
    HostMarker::Touch(HostMarker::File(port_));
    // The loopback listener is the only way the window reaches the host: one that fails stops the
    // host, to be started again.
    if (loopback_ && loopback_->HasFailed() && marker_ && !marker_->stopReason) {
        marker_->stopReason = "Its listener on 127.0.0.1:" + std::to_string(port_) + " failed.";
        marker_->Write(HostMarker::File(port_));
        SetEvent(broken_.Get());
        return;
    }
    // Power may have been plugged in or pulled since the last look.
    awake_.Update();
    UpdateInUse();
    LookAtProgramsWithin(std::chrono::milliseconds(0));
    // Should the watch of their folder have failed.
    ReadEvents();
    LookAtStatusLines();
    LookAtRecords();
    accounts_.Refresh(AgentsRunning());
    activity_.RefreshIfOld();
    if (login_) {
        // Turned on or off outside AgentTerm, in Windows' Settings.
        const bool isOn = login_->IsOn();
        if (loginSaid_ && loginSaid_ != isOn) Broadcast(Message::Of("startAtLogin", isOn));
        loginSaid_ = isOn;
        KeepRunning(isOn);
    }
}

std::vector<EndedSession> Server::EndedSessions() const {
    std::vector<EndedSession> ended;
    for (const SessionInfo& info : Infos()) ended.push_back({info.DisplayName(), info.cwd, info.agent});
    return ended;
}

void Server::UpdateMarker() {
    if (!marker_) return;
    auto ended = EndedSessions();
    if (Json(ended) == Json(marker_->sessions)) return;
    marker_->sessions = std::move(ended);
    marker_->Write(HostMarker::File(port_));
}

void Server::Report(const PartFailure& failure) {
    failures_.push_back(failure);
    if (failures_.size() > failure_log::kLimit) failures_.erase(failures_.begin());
    failure_log::Write(failures_);
    Log("reported: " + failure.Headline());
    BroadcastFailures();
    TellEveryone(notices_.Report(failure, Now()));
}

void Server::TakeBack(const std::string& id) {
    if (std::erase_if(failures_, [&](const PartFailure& failure) { return failure.id == id; }) == 0) return;
    failure_log::Write(failures_);
    BroadcastFailures();
    TellHandled(notices_.HandleFailure(id, Now()));
}

void Server::BroadcastFailures() {
    Broadcast(Message::Of("failures", failures_));
    activity_.Update();
}

}
