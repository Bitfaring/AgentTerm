#pragma once
#include <array>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "AccountUsage.h"
#include "ActivityFeed.h"
#include "AgentRecords.h"
#include "AgentSetup.h"
#include "AwakeKeeper.h"
#include "DeviceRegistry.h"
#include "Files.h"
#include "FolderWatch.h"
#include "Frame.h"
#include "HookEvents.h"
#include "HostMarker.h"
#include "Loop.h"
#include "NoticeCenter.h"
#include "Pictures.h"
#include "Protocol.h"
#include "PushCenter.h"
#include "RemoteListeners.h"
#include "Session.h"
#include "StartAtLogin.h"
#include "Watcher.h"
#include "TabLayout.h"
#include "WebSocket.h"
#include "WebTunnel.h"

namespace agentterm {

/// Keeps the sessions and serves them to the apps: this PC's own window, and the user's devices.
/// All of it happens on one loop. As clients/Sources/AgentTermHost/Server/HostServer.swift, whose protocol it speaks.
///
/// Server.cpp has its start and stop, ServerClients.cpp who gets in and what goes out,
/// ServerMessages.cpp what a client asks, ServerSessions.cpp the terminals, ServerAgents.cpp the
/// agents in them, ServerQuestions.cpp what they are answered, ServerNotices.cpp what the user is told of, ServerFiles.cpp the
/// PC's files and web servers, ServerSettings.cpp what is kept for every app.
class Server {
public:
    Server();
    ~Server();

    /// Empty once it listens on this PC's own address, or why it does not.
    std::string Start();
    /// `Start` gave no problem, but the hosts before this one died again and again.
    bool KeepsDying() const { return isBroken_; }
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
        /// A device's app went to the background, or came back on another connection.
        bool isInBackground = false, isSuperseded = false;
        uint32_t nextMessage = 1;
        message_parts::Joiner joiner;
        std::optional<SessionId> refusedMessage;
        bool asksForRoutes = false;
        std::optional<std::vector<Route>> routesTold;
        /// Its connections to web servers of this PC.
        std::shared_ptr<WebTunnels> tunnels;
        int filesBeingRead = 0;

        bool IsAuthenticated() const { return identity.has_value(); }
        /// This PC's own app.
        bool IsAdmin() const { return identity && !identity->device; }
        bool IsDevice() const { return identity && identity->device; }
        bool IsAway() const { return isInBackground || isSuperseded; }
    };

    // Server.cpp
    /// Whether this host is to run: not when the ones before it keep dying.
    bool NoteStart();
    /// Whether it is started again when it dies: as long as it is started at login.
    void KeepRunning(bool isOn);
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
    /// After a change of who uses the session, driven by `before` until then. Who drives it now is said
    /// also when the size stays as it was: that device reads the answers aloud.
    void Arbitrated(Session& session, std::optional<ClientId> before, bool isResized);
    void AnnounceSize(Session& session);
    SizeDriver DriverOf(const Client& client) const;
    void Titled(SessionId id, const std::string& title);
    void End(Session& session);
    void Exited(SessionId id, int32_t status);
    /// Within so long, once for all that ask.
    void LookAtProgramsWithin(std::chrono::milliseconds delay);
    void LookAtPrograms();
    void LookAfterTyping(ByteView input);

    // ServerAgents.cpp
    std::filesystem::path UsageFile(SessionId id) const;
    void ForgetFiles(SessionId id);
    void WatchEvents();
    void ReadEvents();
    /// A moment later, once for all that is told of meanwhile.
    void ReadEventsSoon();
    /// What one event makes of a session: whether that is to be told at once.
    bool Take(Session& session, const Json& record);
    /// Tells what an agent is at: with its state when that is told, else once for all that follows in
    /// the next moment, as tools can come many a second.
    void TellWork(Session& session, bool isTold);
    /// Whether the session changed by it.
    bool HooksHeard(Session& session, const std::string& agent);
    void TypedAgentFound(Session& session, const std::string& agent);
    void TypedAgentEnded(Session& session);
    /// Says of agents whose hooks were not heard that they have none. Whether a session changed.
    bool LookAtLinks();
    void LookAtStatusLines();
    /// What each agent's session is about and has used, from the agent's own files.
    void LookAtRecords();
    void Typed(Session& session, ByteView input);
    void StateIsNotKnown(Session& session);
    /// The turn may have been stopped, or its agent ended.
    void ForgetState(Session& session);
    /// To the client that asked, or to every one.
    void TellAgentSetup(std::optional<ClientId> to);
    void RunAgentSetup(const std::optional<std::string>& agent, bool isRemoving);

    std::set<std::string> AgentsRunning() const;

    // ServerQuestions.cpp
    /// An agent tells its hooks before it draws its form: how often it is looked for.
    static constexpr int kLooksForForm = 5;
    /// An answer to an agent, or its next instruction, typed into its session.
    void Answer(Client& client, SessionId id, const AgentState& named, const std::string& text, const std::vector<std::string>& picked, int looks = kLooksForForm);
    /// Reads off the terminal which question it is at, once it has settled.
    void LookAtQuestionsSoon(Session& session);
    void QuestionShown(Session& session, const std::string& screen);

    // ServerNotices.cpp
    /// Who a client is told for: this PC's own app, or a device. One that does not say what it is is told none.
    std::optional<std::string> NoticeKey(const Client& client) const;
    /// The devices connected with their app in front. The others are told through Apple.
    std::set<std::string> PresentDevices() const;
    void UpdateNotices();
    void TellEveryone(const Notice& notice);
    /// A notification, on every device.
    void Alert(uint64_t id);
    /// What alerted that this client was not shown.
    void TellUntold(Client& client);
    void TellHandled(const std::vector<Notice>& handled);
    void Seen(const Client& client, SessionId id, const AgentState& named);
    void SendPush(const PushCenter::Push& push);
    void TellPushState(const std::string& device, const Json& state);

    // ServerFiles.cpp
    void SavePicture(Client& client, const Json& id, SessionId session, const std::string& data);
    void ReadFile(Client& client, const Json& id, SessionId session, const std::string& path);
    void OpenWeb(Client& client, const Json& id, double port);
    std::shared_ptr<WebTunnels> TunnelsOf(ClientId id);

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
    const Pictures pictures_{StateDirectory()};
    /// When the programs are looked at next.
    std::optional<Loop::Clock::time_point> lookDue_;
    bool isLookingAtPrograms_ = false;

    std::vector<std::string> folders_;
    TabLayout tabs_;
    ShellSettings shell_;
    std::optional<StartAtLogin> login_;
    bool isLoginChosen_ = false;
    std::optional<bool> loginSaid_;
    bool isInUse_ = true;
    bool isUsedOnDevice_ = false;

    NoticeCenter notices_;
    std::map<SessionId, AgentState> noticesSeen_;
    std::optional<AgentSetupReport> setupReport_;
    std::set<std::string> settingUp_;
    /// Of the loop `setups_`.
    std::unique_ptr<AgentSetup> setup_;
    /// Of the loop `work_`.
    std::unique_ptr<AgentRecords> records_;
    bool isReadingRecords_ = false;
    /// Who waits for the look at the agents, and at what they are set up with, that is under way.
    std::vector<ClientId> agentsAsked_;
    std::vector<std::optional<ClientId>> setupAsked_;
    int listings_ = 0;
    bool isReadingSoon_ = false;
    /// Apart from the usage: the status line writes that several times a second, and the watch of the
    /// hooks' folder is not to wake for it.
    hooks::HookEvents hookEvents_{StateDirectory() / "usage" / "events"};
    /// What was last said of the shells, and when they were looked for.
    mutable std::pair<double, std::optional<Message>> shellSaid_;
    /// Set as it stops: what an agent was asked is not waited for any more.
    const OwnedHandle stopping_{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    bool isBroken_ = false;
    Watcher watcher_;

    /// Last, so that the threads are over before what they use goes.
    Loop loop_{"host"};
    AwakeKeeper awake_;
    RemoteListeners remote_;
    HttpClient http_;
    PushCenter push_;
    ActivityFeed activity_;
    AccountUsageKeeper accounts_;
    Loop work_{"work"};
    /// What a device asked for that may take a while, one after the other: a folder may be on a computer
    /// that does not answer.
    Loop asked_{"asked"};
    /// The agents' services, which may be slow to answer.
    Loop services_{"services"};
    /// Apart from the rest: an agent takes seconds to answer, and the relay may.
    Loop setups_{"setup"};
    /// What goes to one device goes in order. Another's does not wait for it, nor does a notice for
    /// a Live Activity.
    std::array<Loop, 4> pushes_{Loop{"push"}, Loop{"push"}, Loop{"push"}, Loop{"push"}};
    std::unique_ptr<FolderWatch> eventsWatch_;
};

}
