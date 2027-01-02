#include <shlwapi.h>

#include <algorithm>
#include <thread>

#include "Files.h"
#include "Log.h"
#include "Server.h"
#include "TerminalReply.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace {

/// What the drives are in, for an app that goes up from one.
constexpr std::string_view kThisPc = "This PC";
/// Away from the keyboard this long, nobody is taken to be at the PC.
constexpr DWORD kIdleBeforeAway = 5 * 60'000;

std::optional<DirectoryListing> Listing(std::string path, const std::string& home) {
    DirectoryListing listing;
    // An app puts a folder's name after the path it was listed in.
    if (path.starts_with(std::string(kThisPc) + "/")) path.erase(0, kThisPc.size() + 1);
    if (path == kThisPc) {
        listing.path = kThisPc;
        const DWORD drives = GetLogicalDrives();
        for (int drive = 0; drive < 26; ++drive)
            if (drives & (1u << drive)) listing.folders.push_back(std::string(1, char('A' + drive)) + ":");
        return listing;
    }
    listing.path = NormalizedPath(path);
    listing.isHome = SameIgnoringCase(listing.path, home);
    WIN32_FIND_DATAW entry;
    const HANDLE search = FindFirstFileExW((ToPath(listing.path) / L"*").c_str(), FindExInfoBasic, &entry, FindExSearchLimitToDirectories, nullptr, FIND_FIRST_EX_LARGE_FETCH);
    // An empty drive's root has nothing in it, not even ".".
    if (search == INVALID_HANDLE_VALUE && (GetLastError() != ERROR_FILE_NOT_FOUND || !IsFolder(listing.path))) return std::nullopt;
    std::vector<std::wstring> names;
    if (search != INVALID_HANDLE_VALUE) {
        do {
            const std::wstring name = entry.cFileName;
            if (!(entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || (entry.dwFileAttributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM)) || name.starts_with(L".")) continue;
            names.push_back(name);
        } while (FindNextFileW(search, &entry));
        FindClose(search);
    }
    std::sort(names.begin(), names.end(), [](const auto& a, const auto& b) { return StrCmpLogicalW(a.c_str(), b.c_str()) < 0; });
    for (const std::wstring& name : names) listing.folders.push_back(ToUtf8(name));
    const size_t slash = listing.path.rfind('/');
    if (listing.path.size() <= 3)
        listing.parent = kThisPc;
    else if (slash != std::string::npos && slash > 1)
        listing.parent = listing.path.substr(0, slash == 2 ? 3 : slash);
    return listing;
}

TermSize SizeIn(const Json& body) { return body["size"].get<TermSize>(); }

}

void Server::Handle(Client& client, const Message& message) {
    if (LetIn(client, message)) return;
    if (!client.IsAuthenticated()) return Close(client);
    const Json& body = message.body;
    const std::string& name = message.name;
    const auto session = [&] { return FindSession(body["session"].get<SessionId>()); };
    /// A session this client looks at.
    const auto attached = [&]() -> Session* { return client.attached.contains(body["session"].get<SessionId>()) ? session() : nullptr; };

    static const std::set<std::string> kThisPcsOwn = {"createPairingCode", "cancelPairingCode", "listDevices", "revokeDevice", "setRemoteWay", "checkRemoteWays"};
    static const std::set<std::string> kDevicesOwn = {"routes", "pushRegister", "pushUnregister", "liveActivity"};
    if ((kThisPcsOwn.contains(name) && !client.IsAdmin()) || (kDevicesOwn.contains(name) && !client.IsDevice())) return SendError(client, "not allowed");

    if (name == "createPairingCode") {
        const auto code = registry_.CreateCode();
        Send(client, {"pairingCode", {{"code", code.value}, {"expiresAt", code.expiresAt}}});
    } else if (name == "cancelPairingCode") {
        registry_.CancelCode();
    } else if (name == "listDevices") {
        Send(client, DevicesMessage());
    } else if (name == "revokeDevice") {
        Revoke(body["id"]);
    } else if (name == "setRemoteWay") {
        remote_.Set(*WayOf(body["_0"].get<std::string>()), body["on"]);
    } else if (name == "checkRemoteWays") {
        remote_.Tell();
    } else if (name == "routes") {
        client.asksForRoutes = true;
        client.routesTold.reset();
        remote_.Tell();
    } else if (name == "pushRegister") {
        const std::string device = *client.identity->device;
        push_.Register(body["_0"], device, [this, device](const Json& state) { TellPushState(device, state); });
    } else if (name == "pushUnregister") {
        push_.Unregister(*client.identity->device);
        TellPushState(*client.identity->device, push_.StateOf(*client.identity->device));
    } else if (name == "liveActivity") {
        push_.SetActivity(*client.identity->device, Optional<std::string>(body, "token"), Optional<std::string>(body, "startToken"));
    } else if (name == "deviceInBackground") {
        const bool isAway = body["_0"];
        if (!client.IsDevice() || client.isInBackground == isAway) return;
        client.isInBackground = isAway;
        if (isAway) activity_.WentAway(*client.identity->device);
        else TellUntold(client);
    } else if (name == "noticeSeen") {
        Seen(client, body["session"], body["state"].get<AgentState>());
    } else if (name == "handleNotice") {
        const std::string how = body["how"];
        if (!Notice::IsHow(how)) return SendError(client, "malformed message");
        if (const auto notice = notices_.Handle(body["id"].get<uint64_t>(), how, Now())) TellHandled({*notice});
    } else if (name == "list") {
        Send(client, Message::Of("sessions", Infos()));
    } else if (name == "agents") {
        TellAgents(client, body["refresh"]);
    } else if (name == "agentSetupStatus") {
        // What was last known at once: the agents take a while to answer.
        if (setupReport_) Send(client, Message::Of("agentSetup", *setupReport_));
        TellAgentSetup(client.id);
    } else if (name == "runAgentSetup") {
        RunAgentSetup(Optional<std::string>(body, "agent"), body["remove"]);
    } else if (name == "create") {
        Create(client, body["_0"].get<CreateRequest>());
    } else if (name == "attach") {
        Session* found = session();
        if (!found) return SendError(client, "no such session");
        const auto history = Optional<double>(body, "history");
        Attach(client, *found, SizeIn(body), Optional<int64_t>(body, "have"), history ? std::optional(int(std::clamp(*history, 0.0, 1e6))) : std::nullopt, std::nullopt);
    } else if (name == "detach") {
        const SessionId id = body["session"];
        client.attached.erase(id);
        client.behind.erase(id);
        client.awaitingScreen.erase(id);
        if (Session* found = FindSession(id)) {
            const auto before = found->arbiter.Driver();
            Arbitrated(*found, before, found->arbiter.Remove(client.id));
        }
    } else if (name == "resize") {
        if (Session* found = attached()) {
            const auto before = found->arbiter.Driver();
            Arbitrated(*found, before, found->arbiter.Update(client.id, SizeIn(body)));
        }
    } else if (name == "takeControl") {
        if (Session* found = attached()) {
            if (found->arbiter.TakeControl(client.id, SizeIn(body)))
                ApplySize(*found);
            else
                AnnounceSize(*found);
            Used(client);
        }
    } else if (name == "kill") {
        if (Session* found = session()) End(*found);
    } else if (name == "answer") {
        Answer(client, body["session"], body["to"].get<AgentState>(), body["text"], Optional<std::vector<std::string>>(body, "picked").value_or(std::vector<std::string>{}));
    } else if (name == "appInFront") {
        client.isInFront = body["_0"];
        UpdateInUse();
    } else if (name == "used") {
        Used(client);
    } else if (name == "addFolder") {
        AddFolder(client, body["path"]);
    } else if (name == "removeFolder") {
        RemoveFolder(body["path"]);
    } else if (name == "moveFolder") {
        MoveFolder(body["path"], Optional<std::string>(body, "before"));
    } else if (name == "listDirectory") {
        ListDirectory(client, Optional<std::string>(body, "path"));
    } else if (name == "accountUsage") {
        // Asking again is allowed, but not in a tight loop.
        if (body.value("refresh", false)) accounts_.Refresh(AgentsRunning(), AccountUsageKeeper::kAgain);
        Send(client, Message::Of("accountUsage", accounts_.List()));
    } else if (name == "setTabLayout") {
        SetTabs(client, body["_0"].get<TabLayout>());
    } else if (name == "setStartAtLogin") {
        SetStartAtLogin(client, body["_0"]);
    } else if (name == "setKeepAwake") {
        // Nothing to change: the asker is told what is kept.
        if (!awake_.Set(body["_0"].get<bool>())) Send(client, Message::Of("keepAwake", awake_.IsOn()));
    } else if (name == "setKeepAwakeOptions") {
        if (!awake_.Set(body["_0"].get<KeepAwakeOptions>())) Send(client, Message::Of("keepAwakeOptions", awake_.Options()));
    } else if (name == "setShellSettings") {
        SetShell(client, body["_0"].get<ShellSettings>());
    } else if (name == "dismissFailure") {
        // Seen on one device is seen: it goes from every one.
        TakeBack(body["id"]);
    } else if (name == "savePicture") {
        SavePicture(client, body["id"], body["session"], body["data"].get_ref<const std::string&>());
    } else if (name == "readFile") {
        ReadFile(client, body["id"], body["session"], body["path"]);
    } else if (name == "openWeb") {
        OpenWeb(client, body["id"], body["port"]);
    } else if (name == "tunnelOpen") {
        client.tunnels->Open(body["id"], body["port"], port_);
    } else if (name == "tunnelTook") {
        client.tunnels->Took(body["id"], body["bytes"]);
    } else if (name == "tunnelClose") {
        client.tunnels->Close(body["id"]);
    }
}

void Server::JoinPiece(Client& client, const DataFrame& frame) {
    if (!client.IsAuthenticated()) return Refuse(client, "malformed message");
    if (client.refusedMessage == frame.session) {
        if (frame.kind == DataFrame::Kind::MessageEnd) client.refusedMessage.reset();
        return;
    }
    const auto whole = client.joiner.Add(frame);
    const size_t size = whole ? whole->size() : client.joiner.Joined();
    if (size > message_parts::kLargestFromAClient) {
        client.joiner.Reset();
        if (frame.kind == DataFrame::Kind::MessagePart) client.refusedMessage = frame.session;
        return SendError(client, "message too large");
    }
    if (whole) Receive(client, *whole, true);
}

void Server::Handle(Client& client, const DataFrame& frame) {
    if (frame.kind == DataFrame::Kind::MessagePart || frame.kind == DataFrame::Kind::MessageEnd) return JoinPiece(client, frame);
    if (frame.kind == DataFrame::Kind::Tunnel) return client.tunnels->Received(frame.session, frame.payload);
    if (!client.IsAuthenticated() || frame.kind != DataFrame::Kind::Input || !client.attached.contains(frame.session)) return;
    Session* session = FindSession(frame.session);
    if (!session) return;
    if (IsTerminalReply(frame.payload)) {
        // An emulator answering the program's question, not a person typing. Only the answer of the
        // client in use is passed on, and it does not move the session to that client.
        if (session->arbiter.Answerer() == client.id) session->pty->Write(frame.payload);
        return;
    }
    const auto before = session->arbiter.Driver();
    Arbitrated(*session, before, session->arbiter.Activity(client.id));
    Used(client);
    session->pty->Write(frame.payload);
    Typed(*session, frame.payload);
    LookAfterTyping(frame.payload);
}

void Server::TellAgents(Client& client, bool refresh) {
    if (agents_ && !refresh) return Send(client, Message::Of("agents", *agents_));
    // One look for all that ask meanwhile.
    agentsAsked_.push_back(client.id);
    if (agentsAsked_.size() > 1) return;
    work_.Post([this] {
        auto found = FindAgents();
        loop_.Post([this, found = std::move(found)]() mutable {
            agents_ = std::move(found);
            for (const ClientId id : std::exchange(agentsAsked_, {}))
                if (Client* client = Find(id)) Send(*client, Message::Of("agents", *agents_));
        });
    });
}

void Server::ListDirectory(Client& client, const std::optional<std::string>& path) {
    constexpr int kMostAtOnce = 8;
    if (listings_ >= kMostAtOnce) return SendError(client, "cannot open that folder");
    ++listings_;
    // A thread of its own, which nobody waits for: a folder on another computer that does not answer
    // takes Windows a minute to give up.
    std::thread([this, box = loop_.Box(), id = client.id, path = path.value_or(home_), home = home_] {
        const auto listing = Listing(path, home);
        box.Post([this, id, listing] {
            --listings_;
            Client* client = Find(id);
            if (!client) return;
            if (listing)
                Send(*client, Message::Of("directory", *listing));
            else
                SendError(*client, "cannot open that folder");
        });
    }).detach();
}

void Server::Used(const Client& client) {
    if (client.IsDevice() == isUsedOnDevice_) return;
    isUsedOnDevice_ = client.IsDevice();
    UpdateInUse();
}

void Server::UpdateInUse() {
    const bool isInFront = std::any_of(clients_.begin(), clients_.end(), [](const auto& one) { return one.second.IsAuthenticated() && one.second.isInFront; });
    LASTINPUTINFO last{sizeof last, 0};
    const bool isIdle = GetLastInputInfo(&last) && GetTickCount() - last.dwTime >= kIdleBeforeAway;
    const bool isInUse = !isUsedOnDevice_ && (isInFront || !isIdle);
    if (isInUse == isInUse_) return;
    isInUse_ = isInUse;
    Broadcast(Message::Of("macInUse", isInUse));
}

}
