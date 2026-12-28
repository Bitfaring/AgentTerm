#pragma once
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "HostLink.h"
#include "HostMatch.h"
#include "PairedHosts.h"
#include "Pairing.h"
#include "Preferences.h"
#include "Protocol.h"
#include "TabLayout.h"
#include "TabSplit.h"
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
    /// What this window last asked for, and what fits it now.
    TermSize asked, fitting;
    bool isAttached = false;
    /// The screen is being sent: what the emulator answers to it was answered long ago.
    bool isReplaying = false;
    /// The screen that comes does not go on from what is here: that is dropped first.
    bool startsOver = false;
    /// How many lines were above its screen when no program had all of it.
    int linesAbove = 0;
    /// Whether this window decides the size, and if not, which device does.
    bool isDriver = true;
    std::optional<SizeDriver> by;
    /// Whether its program was told that it has the keyboard.
    bool isToldFocused = false;
    /// Out of sight for long, it keeps only its last lines until it is looked at.
    bool keepsFewLines = false;
    uint64_t seenAt = 0, fedAt = 0, fittingSince = 0;
    bool isPacked = false;
};

/// One host as the window sees it: what it says, kept, and what the user asks of it. On the window's
/// thread only.
class HostModel {
public:
    /// What the host told of: of an agent, with its session and state, or a failure that stopped work.
    struct Told {
        uint64_t id = 0;
        std::string title, text, folder;
        std::optional<SessionId> session;
        std::optional<AgentState> state;
        std::vector<std::string> choices;
        bool takesReply = false;
    };

    struct Events {
        /// Something to be drawn anew.
        std::function<void()> changed;
        /// Something went wrong that the user asked for.
        std::function<void(const std::string&)> failed;
        /// The host was paired with by a link: to be kept.
        std::function<void(PairedHost)> paired;
        /// An agent is done or waits and nobody dealt with it, or work was stopped: Windows tells of it.
        std::function<void(const Told&)> alert;
        /// An agent is done or waits, told in the window at once.
        std::function<void(const std::string& words)> noticed;
        /// The host does not know this device any more.
        std::function<void()> unknown;
        /// It was dealt with, here or on another device.
        std::function<void(uint64_t id)> handled;
        /// What is on show of its projects changed: to be kept.
        std::function<void()> arranged;
        /// A program put this in the clipboard.
        std::function<void(const std::string&)> copied;
        /// The agent of the session in front went from one state to another.
        std::function<void(const std::optional<AgentState>& before, const std::optional<AgentState>& now)> stateInFront;
        /// What the agents have of the app's in their configuration.
        std::function<void()> setUp;
        /// Something that is counted, when the user allows it.
        std::function<void(const ReportedEvent&)> report;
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
    /// What to look at when it cannot be reached. Empty for this PC.
    std::string Advice() const { return IsLocal() ? std::string() : ReachAdvice(routes_, "this PC", name_); }
    /// The host that answers is not the one this app comes with, or speaks another version.
    const std::optional<HostMatchWords>& OtherHost() const { return otherHost_; }
    /// Stops this PC's host and starts this app's own in its place. Its sessions end with it.
    void RestartHost();
    void TryAgain();

    // What the host says.
    const std::vector<SessionInfo>& Sessions() const { return sessions_; }
    const std::vector<std::string>& Folders() const { return folders_; }
    const std::optional<std::vector<AgentInfo>>& Agents() const { return agents_; }
    /// They were asked for again, and the host has not answered yet.
    bool IsLookingForAgents() const { return isLooking_; }
    const std::vector<PartFailure>& Failures() const { return failures_; }
    const std::vector<DeviceInfo>& Devices() const { return devices_; }
    const std::vector<RemoteWayState>& Ways() const { return ways_; }
    const std::optional<DirectoryListing>& Directory() const { return directory_; }
    const ShellSettings& Shell() const { return shell_; }
    const std::string& LoginShell() const { return loginShell_; }
    /// Whether it is on Windows: its shells are not at places as "/bin/zsh".
    bool IsWindows() const { return IsLocal() || !loginShell_.starts_with('/'); }
    const std::vector<std::string>& Shells() const { return shells_; }
    std::optional<bool> StartsAtLogin() const { return startsAtLogin_; }
    bool KeepsAwake() const { return keepsAwake_; }
    const KeepAwakeOptions& AwakeOptions() const { return awakeOptions_; }
    /// The link a device scans or takes, and when it is no longer good. Nothing while there is no
    /// code or no way to reach this PC.
    std::optional<std::string> PairingLink() const;
    bool HasCode() const { return code_.has_value(); }
    double CodeEnds() const { return codeEnds_; }

    /// What an agent's account has left, when its service said.
    const AccountUsage* Account(const std::string& agent) const;
    const std::optional<AgentSetupReport>& Setup() const { return setup_; }
    /// The name of an agent, installed or not.
    std::string AgentName(const std::string& agent) const;
    FloatingNotices& Notices() { return notices_; }

    /// The sessions in the order of their tabs.
    std::vector<const SessionInfo*> Tabs() const;
    /// Those of a project: a folder of the list, or, for an empty one, those in none of them.
    std::vector<const SessionInfo*> TabsIn(const std::string& project) const;
    bool IsPinned(const SessionInfo& session) const { return tabs_.IsPinned(session.LayoutId()); }
    const SessionInfo* Find(const std::string& layoutId) const;
    const SessionInfo* Find(SessionId id) const;

    // What this window shows of it.
    /// The project whose tabs are in the strip.
    const std::string& Project() const { return project_; }
    TabSplit::Members Members() const { return MembersOf(project_); }
    const TabSplit& Split() const;
    const std::map<std::string, TabSplit>& Splits() const { return splits_; }
    /// The session the keyboard is in.
    const SessionInfo* Selected() const { return Find(selected_); }
    OpenTerminal* Shown() { return ShownIn(selected_); }
    OpenTerminal* ShownIn(const std::string& layoutId);
    /// Where the next session starts.
    const std::optional<std::string>& SelectedFolder() const { return folder_; }
    /// The folder picked in the list, until a session is.
    const std::string& PickedFolder() const { return picked_; }
    void Select(const SessionInfo& session);
    void SelectFolder(const std::string& path);
    /// The next or the one before in the strip, from the selected one on and around.
    void SelectBeside(int by);
    void FocusPart(SplitPart part);
    /// Shows a tab on the right or below, a new shell when none is left, or hides it.
    void TogglePart(SplitPart part);
    void ShowIn(const std::string& layoutId, SplitPart part);
    void SetAcross(double share);
    void SetDown(double share);

    /// That a session is on show, in so many cells: has the host send it, and tells it the size.
    void Follow(const std::string& layoutId, TermSize size, int cellWidth, int cellHeight);
    /// The sessions on show, all of them.
    void SetOnShow(std::vector<std::string> layoutIds) { onShow_ = std::move(layoutIds); }
    /// Whether a terminal does not have the size yet that fits it.
    bool HasSizesToTell() const;
    /// Those that stayed as they are for so many milliseconds: a size on the way there is of no
    /// use. Returns whether some did not yet.
    bool TellSizes(uint64_t stayed);
    /// Tells the programs that ask which of them has the keyboard: the one in front, or none.
    void TellFocus(bool hasKeyboard);
    /// Every second or so. Packs the lines of terminals that are quiet, and drops most of those out
    /// of sight for long: the host has them all.
    void Rest(bool isShown);
    void SetLooks(const Preferences& looks);

    // What the user asks.
    /// Whether something can be started now; says why not otherwise.
    bool CanStart();
    void Launch(const AgentInfo* agent);
    /// A shell in the home folder with a command typed in, not run.
    void LaunchTyped(const std::string& title, const std::string& command);
    void End(const SessionInfo& session);
    void Type(const Bytes& data);
    void TypeTo(const OpenTerminal& open, const Bytes& data);
    /// Something the user should know of what was typed.
    void Fail(const std::string& words) { events_.failed(words); }
    void TakeControl(const std::string& layoutId);
    /// Typed in the window or clicked: someone is there.
    void SayUsed();
    /// An answer from a notification: typed by the host only while the agent still asks that.
    void Answer(SessionId session, const AgentState& state, const std::string& text);
    void DismissNotice(uint64_t id);
    void RefreshAccounts();
    void AskForSetup();
    void RunSetup(const std::optional<std::string>& agent, bool isRemoval);
    void Pin(const SessionInfo& session, bool isPinned);
    void MoveTab(const std::string& id, const std::optional<std::string>& before);
    void MoveTabAfter(const std::string& id, const std::string& target);
    /// `isChosen`: it is picked in the list once the host has it.
    void AddFolder(const std::string& path, bool isChosen = true);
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
    /// Whether the app is the one in use.
    void SayActive(bool isActive);
    /// Whether this host's sessions are before the user's eyes: its terminals on screen, in the app
    /// in use.
    void SetLookedAt(bool isLookedAt);

private:
    HostModel(HostLink::Target target, HostKeeper* keeper, std::string id, std::string name, uint16_t port, ToWindow toWindow, const Preferences& looks, Events events);
    void Changed(HostLink::State state, const std::string& reason);
    void Received(const Message& message);
    void Read(const Message& message);
    void Output(SessionId id, const Bytes& data);
    void TookSessions(std::vector<SessionInfo> sessions);
    void Attached(const Json& body);
    void Compare(const Json& welcome);
    void ReplaceOldHost();
    /// The session in front is before the user's eyes: what it told of is seen, on every device.
    /// Only once it comes to the front; what is said there while it is, is told as anywhere.
    void SeeFront();
    std::string Where() const { return IsLocal() ? std::string("this PC") : name_; }

    std::string ProjectOf(const SessionInfo& session) const;
    TabSplit::Members MembersOf(const std::string& project) const;
    /// After the sessions, the folders or the tabs changed. `before` are the tabs there were of
    /// each project.
    /// Has the host send those that are not on show too, their last lines.
    void AttachRest();
    void Tidy(const std::map<std::string, TabSplit::Members>& before);
    std::map<std::string, TabSplit::Members> AllMembers() const;
    /// The tabs are about to take another order: those on show stay on show.
    void KeepShown();
    /// The session in front is the one the split says.
    void AdoptFront();
    void Refused(const std::string& words, std::optional<int64_t> request);
    OpenTerminal* OpenOf(SessionId id);
    OpenTerminal& Open(const SessionInfo& info);
    void Send(std::string name, Json body = Json::object());
    void Arrange(const TabLayout& tabs);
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
    /// The version of the protocol the host speaks, while connected to it.
    std::optional<int> protocol_;
    std::optional<HostMatchWords> otherHost_;
    /// The host that runs is to give way to this app's own, once it holds no session.
    bool isOld_ = false;
    std::vector<SessionInfo> sessions_;
    std::vector<std::string> folders_;
    TabLayout tabs_;
    /// The sessions in the order of their tabs, by their names there: asked for many times in every
    /// picture. Made again after `sessions_` or `tabs_` changed.
    mutable std::optional<std::vector<std::pair<std::string, const SessionInfo*>>> order_;
    const std::vector<std::pair<std::string, const SessionInfo*>>& Order() const;
    std::optional<std::vector<AgentInfo>> agents_;
    bool isLooking_ = false;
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
    std::string project_, picked_, selected_;
    std::map<std::string, TabSplit> splits_;
    std::vector<std::string> onShow_;
    std::map<std::string, AccountUsage> accounts_;
    std::optional<AgentSetupReport> setup_;
    FloatingNotices notices_;
    /// The last told as seen, not to say it again with every picture.
    std::pair<SessionId, std::optional<AgentState>> seen_;
    /// What was told and may still be due as a notification.
    std::map<uint64_t, Told> told_;
    std::optional<std::string> folder_;
    TermSize grid_{80, 24};
    int cellWidth_ = 8, cellHeight_ = 16;
    int64_t request_ = 0;
    /// Those this window asked for that did not come yet.
    std::set<int64_t> launched_;
    /// The folder being added, picked once the host has it.
    std::optional<std::string> adding_;
    /// The sessions were said once.
    bool isListed_ = false;
    bool isActive_ = false, isLookedAt_ = false;
    /// As the host last said: it is told of use only when it says there was none.
    bool saysInUse_ = true;
    bool saidKeysDropped_ = false;

    std::unique_ptr<HostLink> link_;
};

}
