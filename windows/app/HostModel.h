#pragma once
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "HostLink.h"
#include "PairedHosts.h"
#include "Pairing.h"
#include "Preferences.h"
#include "Protocol.h"
#include "TabLayout.h"
#include "Terminal.h"

namespace agentterm {

/// A session as this window shows it.
struct OpenTerminal {
    OpenTerminal(const SessionInfo& info, const Preferences& looks);

    SessionId id;
    std::string layoutId;
    Terminal terminal;
    /// How much of the session's output is here, counted as the host counts it.
    std::optional<int64_t> have;
    /// What this window last asked for.
    TermSize asked;
    bool isAttached = false;
    /// The screen is being sent: what the emulator answers to it was answered long ago.
    bool isReplaying = false;
    /// Whether this window decides the size, and if not, which device does.
    bool isDriver = true;
    std::optional<SizeDriver> by;
};

/// One host as the window sees it: what it says, kept, and what the user asks of it. On the window's
/// thread only.
class HostModel {
public:
    struct Events {
        /// Something to be drawn anew.
        std::function<void()> changed;
        /// Something went wrong that the user asked for.
        std::function<void(const std::string&)> failed;
        /// The host was paired with by a link: to be kept.
        std::function<void(PairedHost)> paired;
        /// A program put this in the clipboard.
        std::function<void(const std::string&)> copied;
    };

    /// This PC's own.
    HostModel(HostKeeper& keeper, ToWindow toWindow, const Preferences& looks, Events events);
    HostModel(const PairedHost& host, ToWindow toWindow, const Preferences& looks, Events events);
    /// Pairs with a host by its link first.
    HostModel(const PairingInfo& info, ToWindow toWindow, const Preferences& looks, Events events);
    ~HostModel();

    bool IsLocal() const { return keeper_ != nullptr; }
    /// Its number among the paired ones; empty for this PC.
    const std::string& Id() const { return id_; }
    const std::string& Name() const { return name_; }
    HostLink::State State() const { return state_; }
    const std::string& Reason() const { return reason_; }
    void TryAgain();

    // What the host says.
    const std::vector<SessionInfo>& Sessions() const { return sessions_; }
    const std::vector<std::string>& Folders() const { return folders_; }
    const std::optional<std::vector<AgentInfo>>& Agents() const { return agents_; }
    const std::vector<PartFailure>& Failures() const { return failures_; }
    const std::vector<DeviceInfo>& Devices() const { return devices_; }
    const std::vector<RemoteWayState>& Ways() const { return ways_; }
    const std::optional<DirectoryListing>& Directory() const { return directory_; }
    const ShellSettings& Shell() const { return shell_; }
    const std::string& LoginShell() const { return loginShell_; }
    const std::vector<std::string>& Shells() const { return shells_; }
    std::optional<bool> StartsAtLogin() const { return startsAtLogin_; }
    bool KeepsAwake() const { return keepsAwake_; }
    const KeepAwakeOptions& AwakeOptions() const { return awakeOptions_; }
    /// The link a device scans or takes, and when it is no longer good. Nothing while there is no
    /// code or no way to reach this PC.
    std::optional<std::string> PairingLink() const;
    bool HasCode() const { return code_.has_value(); }
    double CodeEnds() const { return codeEnds_; }

    /// The sessions in the order of their tabs.
    std::vector<const SessionInfo*> Tabs() const;
    /// Those of a folder, or of none of the folders.
    std::vector<const SessionInfo*> TabsIn(const std::optional<std::string>& folder) const;
    bool IsPinned(const SessionInfo& session) const { return tabs_.IsPinned(session.LayoutId()); }

    // What this window shows of it.
    const SessionInfo* Selected() const { return Find(selected_); }
    OpenTerminal* Shown() { return ShownIn(selected_); }
    const std::optional<std::string>& SelectedFolder() const { return folder_; }
    void Select(const SessionInfo& session);
    void SelectFolder(const std::string& path);
    /// The next or the one before, from the selected one on and around.
    void SelectBeside(int by);

    /// How many cells a terminal has room for in the window, and how large they are.
    void SetGrid(TermSize size, int cellWidth, int cellHeight);
    void SetLooks(const Preferences& looks);

    // What the user asks.
    void Launch(const AgentInfo* agent);
    void End(const SessionInfo& session);
    void Type(const Bytes& data);
    void TakeControl();
    void Pin(const SessionInfo& session, bool isPinned);
    void MoveTab(const std::string& id, const std::optional<std::string>& before);
    void AddFolder(const std::string& path);
    void RemoveFolder(const std::string& path);
    void MoveFolder(const std::string& path, const std::optional<std::string>& before);
    void Browse(const std::optional<std::string>& path);
    void RefreshAgents();
    void AskForCode();
    void DropCode();
    void CheckWays();
    void TurnWay(RemoteWay way, bool isOn);
    void RemoveDevice(const std::string& id);
    void SetShell(const ShellSettings& settings);
    void SetStartAtLogin(bool isOn);
    void SetKeepAwake(bool isOn);
    void SetAwakeOptions(const KeepAwakeOptions& options);
    void DismissFailure(const std::string& id);
    void SayInFront(bool isInFront);
    void SayUsed();

private:
    HostModel(HostLink::Target target, HostKeeper* keeper, std::string id, std::string name, uint16_t port, ToWindow toWindow, const Preferences& looks, Events events);
    void Changed(HostLink::State state, const std::string& reason);
    void Received(const Message& message);
    void Read(const Message& message);
    void Output(SessionId id, const Bytes& data);
    void TookSessions(std::vector<SessionInfo> sessions);
    void Attached(const Json& body);
    void ReplaceOldHost();

    const SessionInfo* Find(const std::string& layoutId) const;
    OpenTerminal* ShownIn(const std::string& layoutId);
    OpenTerminal* OpenOf(SessionId id);
    OpenTerminal& Open(const SessionInfo& info);
    /// Has the host send the selected session, and tells it the size there is room for.
    void Follow();
    void Send(std::string name, Json body = Json::object());
    void SendUnnamed(std::string name, Json value);

    HostKeeper* const keeper_;
    std::string id_, name_;
    const uint16_t port_;
    std::string pairedToken_;
    std::vector<Route> routes_;
    Preferences looks_;
    const Events events_;

    HostLink::State state_ = HostLink::State::Connecting;
    std::string reason_;
    std::string release_;
    std::vector<SessionInfo> sessions_;
    std::vector<std::string> folders_;
    TabLayout tabs_;
    std::optional<std::vector<AgentInfo>> agents_;
    std::vector<PartFailure> failures_;
    std::vector<DeviceInfo> devices_;
    std::vector<RemoteWayState> ways_;
    std::optional<DirectoryListing> directory_;
    ShellSettings shell_;
    std::string loginShell_;
    std::vector<std::string> shells_;
    std::optional<bool> startsAtLogin_;
    bool keepsAwake_ = false;
    KeepAwakeOptions awakeOptions_;
    std::optional<std::string> code_;
    double codeEnds_ = 0;

    std::map<std::string, std::unique_ptr<OpenTerminal>> terminals_;
    std::string selected_;
    std::optional<std::string> folder_;
    TermSize grid_{80, 24};
    int cellWidth_ = 8, cellHeight_ = 16;
    int64_t request_ = 0;
    bool isInFront_ = false;

    std::unique_ptr<HostLink> link_;
};

}
