#pragma once
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "AwakeKeeper.h"
#include "DeviceRegistry.h"
#include "Frame.h"
#include "HostMarker.h"
#include "Loop.h"
#include "Protocol.h"
#include "RemoteListeners.h"
#include "Session.h"
#include "StartAtLogin.h"
#include "TabLayout.h"
#include "WebSocket.h"

namespace agentterm {

/// Keeps the sessions and serves them to the apps: this PC's own window, and the user's devices.
/// All of it happens on one loop. As Sources/AgentTermHost/HostServer.swift, whose protocol it speaks.
///
/// Server.cpp has its start and stop, ServerClients.cpp who gets in and what goes out,
/// ServerMessages.cpp what a client asks, ServerSessions.cpp the terminals, ServerSettings.cpp what
/// is kept for every app.
class Server {
public:
    Server();
    ~Server();

    /// Empty once it listens on this PC's own address, or why it does not.
    std::string Start();
    /// Ends the sessions with it.
    void Stop();
    uint16_t Port() const { return port_; }
    /// Set when the host cannot go on and is to be started again.
    HANDLE Broken() const { return broken_.Get(); }

private:
    struct Client {
        ClientId id = 0;
        std::shared_ptr<Connection> connection;
        /// Nothing for this PC's own address.
        std::optional<RemoteWay> way;
        std::string name;
        std::optional<std::string> kind;
        std::optional<DeviceRegistry::Identity> identity;
        std::optional<SecureReceiver> receiver;
        std::optional<SecureSender> sender;
        std::set<SessionId> attached;
        /// Sessions it is not sent the output of, as it does not read, and up to where it has it.
        std::map<SessionId, int64_t> behind;
        /// Its screen is being written out: what the session writes meanwhile waits here.
        struct AwaitingScreen {
            uint64_t attachment = 0;
            std::vector<DataFrame> output;
        };
        std::map<SessionId, AwaitingScreen> awaitingScreen;
        size_t unsent = 0;
        bool isRefused = false;
        bool isInFront = false;
        uint32_t nextMessage = 1;
        message_parts::Joiner joiner;
        std::optional<SessionId> refusedMessage;
        bool asksForRoutes = false;
        std::optional<std::vector<Route>> routesTold;

        bool IsAuthenticated() const { return identity.has_value(); }
        /// This PC's own app.
        bool IsAdmin() const { return identity && !identity->device; }
        bool IsDevice() const { return identity && identity->device; }
    };

    // Server.cpp
    void NoteStart();
    void LookRegularly();
    void Report(const PartFailure& failure);
    void TakeBack(const std::string& id);
    void BroadcastFailures();
    void UpdateMarker();
    std::vector<EndedSession> EndedSessions() const;

    // ServerClients.cpp
    void Accept(SOCKET socket, std::optional<RemoteWay> way);
    void Received(ClientId id, Opcode opcode, const Bytes& data);
    void Receive(Client& client, ByteView data, bool isText);
    void Greeted(Client& client, ByteView greeting, const std::array<uint8_t, ChannelKey::kIdLength>& key);
    void Close(Client& client);
    void CloseSoon(ClientId id);
    void Drop(ClientId id);
    void Refuse(Client& client, const std::string& reason);
    void Send(Client& client, const Message& message);
    void Send(Client& client, const DataFrame& frame);
    void SendError(Client& client, const std::string& words, std::optional<int64_t> request = std::nullopt);
    void Transmit(Client& client, ByteView data, bool isText);
    void TransmitAsIs(Client& client, ByteView data, Opcode opcode);
    /// To every client that signed in.
    void Broadcast(const Message& message, const Client* except = nullptr);
    void BroadcastDevices();
    Message DevicesMessage() const;
    bool LetIn(Client& client, const Message& message);
    void Admit(Client& client, DeviceRegistry::Identity identity);
    void Revoke(const std::string& device);
    void CatchUp(Client& client);
    Client* Find(ClientId id);

    // ServerMessages.cpp
    void Handle(Client& client, const Message& message);
    void Handle(Client& client, const DataFrame& frame);
    void JoinPiece(Client& client, const DataFrame& frame);
    void TellAgents(Client& client, bool refresh);
    void TellAgentSetup(Client& client);
    void ListDirectory(Client& client, const std::optional<std::string>& path);
    void Used(const Client& client);
    void UpdateInUse();

    // ServerSessions.cpp
    std::vector<SessionInfo> Infos() const;
    Session* FindSession(SessionId id);
    void BroadcastSessions();
    void Create(Client& client, const CreateRequest& request);
    void Attach(Client& client, Session& session, TermSize size, std::optional<int64_t> have, std::optional<int> history, std::optional<int64_t> request);
    void SendScreen(Client& client, Session& session, std::optional<int> history);
    void SendReplay(Client& client, Session& session, ByteView replay, int64_t from, std::optional<int> above);
    void Record(SessionId id, const Bytes& output);
    void TypeWhenReady(Session& session, const Bytes& output);
    void ApplySize(Session& session);
    void AnnounceSize(Session& session);
    SizeDriver DriverOf(const Client& client) const;
    void Titled(SessionId id, const std::string& title);
    void End(Session& session);
    void Exited(SessionId id, int32_t status);
    void LookAtProgramsSoon();

    // ServerSettings.cpp
    std::vector<std::string> LoadSettings();
    void SaveSettings();
    void SetShell(Client& client, const ShellSettings& settings);
    Message ShellMessage() const;
    void SetStartAtLogin(Client& client, bool isOn);
    void SetTabs(const Client& client, const TabLayout& tabs);
    void AddFolder(Client& client, const std::string& path);
    void RemoveFolder(const std::string& path);
    void MoveFolder(const std::string& path, const std::optional<std::string>& before);
    void FoldersChanged();

    const std::string home_;
    uint16_t port_ = 0;
    DeviceRegistry registry_;
    std::unique_ptr<Listener> loopback_;
    OwnedHandle broken_;

    std::map<ClientId, Client> clients_;
    ClientId nextClient_ = 1;
    std::map<SessionId, std::unique_ptr<Session>> sessions_;
    SessionId nextSession_ = 1;
    uint64_t attachments_ = 0;
    std::optional<std::vector<AgentInfo>> agents_;
    std::vector<PartFailure> failures_;
    std::optional<HostMarker> marker_;
    bool isLookingSoon_ = false;

    std::vector<std::string> folders_;
    TabLayout tabs_;
    ShellSettings shell_;
    std::optional<StartAtLogin> login_;
    bool isLoginChosen_ = false;
    std::optional<bool> loginSaid_;
    bool isInUse_ = true;
    bool isUsedOnDevice_ = false;

    /// Last, so that both threads are over before what they use goes.
    Loop loop_{"host"};
    AwakeKeeper awake_;
    RemoteListeners remote_;
    Loop work_{"work"};
};

}
