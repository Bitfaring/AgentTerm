import AgentTermClient
import AgentTermHost
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import AppKit
import Combine
import SwiftUI

struct PairingCode: Equatable {
    let code: String
    let expiresAt: Date
}

struct Folder: Identifiable, Hashable {
    let path: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

enum ConnectionStatus: Equatable {
    case connecting
    case connected
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var status: ConnectionStatus = .connecting
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var sessions: [SessionInfo] = []
    @Published private(set) var agents: [AgentInfo] = []
    @Published private(set) var agentsLoaded = false
    @Published var selectedFolder: String? {
        didSet {
            guard selectedFolder != oldValue else { return }
            // Another folder: its own worktree, unless a session says otherwise.
            if let shownWorktree, let selectedFolder, WorktreePath.belongs(shownWorktree, to: selectedFolder) == false || shownWorktree == selectedFolder {
                self.shownWorktree = nil
            } else if selectedFolder == nil {
                shownWorktree = nil
            }
            folderChanged()
        }
    }
    /// The worktree of the selected folder the side panel shows (#23, #33),
    /// nil for the folder itself.
    @Published var shownWorktree: String? { didSet { if shownWorktree != oldValue { folderChanged() } } }
    /// What the side panel shows: the worktree picked, or the folder.
    var panelFolder: String? { shownWorktree ?? selectedFolder }
    /// What is in front, the session, the page, the diff and the item each
    /// group shows (`groupShown`), is told by `front` only, not by the
    /// whole model: opening or picking a tab updated every view of the
    /// window, 20 to 45 ms of the main thread, and only what shows the tab
    /// in front need be (#178, the owner's decision, 2026-11-21).
    let front = FrontState()

    var selectedSession: SessionID? {
        willSet { if newValue != selectedSession { front.objectWillChange.send() } }
        // The side panel shows the worktree of the session in front, however
        // it came to be selected (#23).
        didSet {
            hideNoticeOfTheSessionInFront()
            if selectedSession != oldValue { frontChanged() }
            guard selectedSession != oldValue, let session = sessions.first(where: { $0.id == selectedSession }) else { return }
            if let project = WorktreePath.project(of: session.cwd), folders.contains(where: { $0.path == project }) {
                if selectedFolder != project { selectedFolder = project }
                shownWorktree = session.cwd
            } else if folders.contains(where: { $0.path == session.cwd }) {
                shownWorktree = nil
            }
        }
    }
    /// Sessions currently sized by another device, with that device's grid.
    @Published private(set) var foreignSizes: [SessionID: TermSize] = [:]
    /// Who decides each of those sizes, when the host says (#120).
    @Published private(set) var sizeDrivers: [SessionID: SizeDriver] = [:]
    @Published private(set) var diff: DiffSnapshot?
    /// The changes whose diffs are open, with the folder each is in, in the
    /// Diffs tab of their project (#127). A diff keeps both: looking at a
    /// session of another folder changes which folder the side panel shows,
    /// and must not close it. Each follows its change, as the one diff tab
    /// did before.
    @Published private(set) var diffTabs: [OpenDiff] = []
    /// The diff shown, or last shown, by its tab id.
    @Published private(set) var diffShownID: String?
    /// The diff shown, or the last one shown.
    var diffTab: OpenDiff? { diffTabs.first { $0.tabID == diffShownID } ?? diffTabs.last }

    struct OpenDiff: Equatable {
        let folder: String
        var file: FileDiff
        /// The commit whose change to the file this is (#36); nil for a
        /// change that is not committed yet, which the Git tab's list follows.
        var commit: CommitInfo?
        /// What the diff is of when it is not a commit's: "STASH" (#38).
        var label: String?
        /// The file is changed inside a submodule (#44), which `folder`
        /// then is: the tab goes when nothing is changed there any more.
        var inSubmodule = false

        /// Its id among the tabs: its folder, what it is of, its file; not
        /// whether it is staged, which it follows.
        var tabID: String { "d:" + folder + "\n" + (commit?.hash ?? "") + "\n" + file.path }
    }
    /// Whether the diff's tab is the one in front.
    private(set) var diffInFront = false {
        willSet { if newValue != diffInFront { front.objectWillChange.send() } }
        didSet { if diffInFront, !oldValue { frontChanged() } }
    }
    /// The browser's tab in front, when one is (#76): before a file, the
    /// diff or a session.
    var browserInFront: String? {
        willSet { if newValue != browserInFront { front.objectWillChange.send() } }
        didSet { if browserInFront != nil, browserInFront != oldValue { frontChanged() } }
    }
    private var observers: Set<AnyCancellable> = []
    /// The commit message being written, by folder.
    @Published var commitMessages: [String: String] = [:]
    @Published private(set) var isCommitting = false
    /// What each agent's account has used and has left, by agent.
    @Published private(set) var accountUsage: [String: AccountUsage] = [:]

    /// Asks the agents' services again.
    func refreshAccountUsage() {
        connection?.send(.accountUsage(refresh: true))
    }

    /// How the running host's version compares with this app's. A host
    /// keeps running across an update of the app, so after one it can be
    /// the old version's.
    @Published private(set) var hostMatch = ProtocolMatch.same

    /// A host that speaks this app's protocol but was built from other
    /// sources than the host this app comes with (#121): one left running
    /// when the app was updated, the release it says it is from, and how
    /// that compares with this app's. Nil when it is the same host, or when
    /// that is not known (a host before protocol 23, a build outside an app
    /// bundle). A release that changes nothing of the host is not pointed
    /// out: restarting the host ends its sessions.
    @Published private(set) var otherBuildOfHost: OtherBuildOfHost?

    struct OtherBuildOfHost: Equatable {
        let release: String?
        let match: ProtocolMatch
    }

    static func otherBuild(release: String?, revision: String?, own: String? = AppVersion.hostRevision) -> OtherBuildOfHost? {
        guard let revision, let own, revision != own else { return nil }
        return OtherBuildOfHost(release: release, match: AppVersion.match(host: release))
    }

    /// Parts of AgentTerm on the Mac on screen that stopped without being
    /// asked to, as its host reports them, until they are dismissed.
    @Published private(set) var failures: [PartFailure] = []

    /// The user has seen it: it goes here and on every other device.
    func dismiss(_ failure: PartFailure) {
        failures.removeAll { $0.id == failure.id }
        connection?.send(.dismissFailure(id: failure.id))
    }

    /// When this Mac's host died lately, as the app saw it go. A host that
    /// dies this often within a minute is not started again by itself.
    private var hostDeaths: [Date] = []
    /// Three times in sixty seconds, as the host counts too.
    static let deathsThatBreak = HostMarker.deathsThatBreak
    static let deathWindow = HostMarker.deathWindow
    /// True when the host died too often to be started again by itself.
    @Published private(set) var hostBroken = false
    /// How often it died within the minute, for saying so.
    @Published private(set) var recentDeaths = 0
    /// How the last host this app started ended, in words, once it has.
    @Published private(set) var lastHostExit: String?
    /// The host this app started last, and whether it ever answered.
    private var launchedHost: pid_t?
    private var launchedHostAnswered = false
    /// Counts the starts, so that what is learnt of one that is over is dropped.
    private var launchCount = 0
    /// Why the host this app started could not be started: it ended
    /// before it ever answered.
    private var launchFailure: String?

    /// What the launch screen says when the host keeps dying.
    var brokenReason: String {
        var text = "It stopped unexpectedly \(recentDeaths) times within a minute, so it is not started again by itself."
        if let lastHostExit { text += " The last time, \(lastHostExit)." }
        text += " Try Again starts it; its log is \((DaemonLauncher.logFile.path as NSString).abbreviatingWithTildeInPath)."
        return text
    }

    /// Stops the host that is running and starts this app's own in its
    /// place. Its sessions end with it.
    func restartHost() {
        let port = port
        hostMatch = .same
        otherBuildOfHost = nil
        otherHost = nil
        otherHostPID = nil
        launchedDaemon = false
        connectAttempts = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let listener = DaemonLauncher.listener(onPort: port)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Never a program that is not a host (#204); and nothing
                // stopped is said, and not counted as stopping (#306): the
                // next time the host dies is a death.
                let restart = DaemonLauncher.restart(of: listener)
                guard case .stop(let pid) = restart else {
                    self.notice = restart.refusal(port: port)
                    return
                }
                self.stoppingHost = true
                DispatchQueue.global(qos: .userInitiated).async { DaemonLauncher.stop(pid) }
            }
        }
    }

    /// What listens on this Mac's port when it is not the host this app
    /// ships with.
    enum PortHolder: Equatable {
        /// The host of another copy of AgentTerm, by its path. It may be an
        /// older version.
        case otherCopysHost(path: String)
        /// A program that is not an AgentTerm host at all (#204), by its
        /// name: a proxy in front of the host, say. The app never stops it.
        case otherProgram(name: String, port: UInt16)
    }

    /// Set when what answered on this Mac's port is not the host this app
    /// ships with.
    @Published private(set) var otherHost: PortHolder?
    /// The other copy's host, which Use This App's Host stops; never set
    /// for a program that is not a host.
    private var otherHostPID: pid_t?

    /// Looks at which program is the host, off the main thread.
    private func checkWhoseHost() {
        let port = port
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let listener = DaemonLauncher.listener(onPort: port)
            let foreign = listener.flatMap { DaemonLauncher.isBundled($0.path) ? nil : $0 }
            // Another copy's host is an `agenttermd`; anything else is said
            // by its name, and is not offered to be stopped (#204).
            let holder: PortHolder? = foreign.map {
                DaemonLauncher.isAHost($0.path)
                    ? .otherCopysHost(path: $0.path) : .otherProgram(name: ($0.path as NSString).lastPathComponent, port: port)
            }
            DispatchQueue.main.async {
                self?.otherHost = holder
                self?.otherHostPID = foreign.flatMap { DaemonLauncher.isAHost($0.path) ? $0.pid : nil }
            }
        }
    }

    /// Stops the other copy's host and starts this app's own in its place.
    /// The sessions the other host holds end with it.
    func replaceOtherHost() {
        guard let pid = otherHostPID else { return }
        stoppingHost = true
        otherHost = nil
        otherHostPID = nil
        // The connection closes when the host goes; reconnecting then
        // starts the bundled one.
        launchedDaemon = false
        connectAttempts = 0
        DaemonLauncher.stop(pid)
    }

    /// How the tabs of the middle pane are arranged: order, pins and groups.
    /// The host keeps it, so the phones show the same pins and groups.
    @Published var tabLayout = AppModel.savedTabLayout() {
        didSet {
            guard tabLayout != oldValue else { return }
            saveTabLayout()
            if tabLayoutKnown, !applyingHostLayout { connection?.send(.setTabLayout(tabLayout)) }
        }
    }
    /// True once the host has sent the arrangement it keeps.
    var tabLayoutKnown = false
    private var applyingHostLayout = false

    /// The panes of each project's place in the middle of the window
    /// (#69), by the project's folder; "" for the sessions of no folder in
    /// the list. Kept by this app, for each Mac it shows.
    @Published var workspaces: [String: PaneLayout] = AppModel.savedWorkspaces(for: nil) {
        didSet { if workspaces != oldValue { saveWorkspaces() } }
    }
    /// The project whose panes are on show.
    @Published var shownProject = ""
    /// How each agent's own page and shells are laid out beside it in its
    /// tab, by the tab id of its session.
    @Published var agentAreas: [String: AgentArea] = AppModel.savedAgentAreas(for: nil) {
        didSet { if agentAreas != oldValue { saveAgentAreas() } }
    }
    /// The part of an agent's area the keyboard is in, by the agent's tab.
    @Published var agentAreaFocus: [String: AgentAreaPart] = [:]
    /// The part of an agent's area shown alone for a while, filling it
    /// (#69); not kept when the app quits.
    @Published var agentAreaAlone: [String: AgentAreaPart] = [:]
    /// The user's Shells tabs split as an agent's area is, by the group's
    /// tab: a shell on the right and one below (the owner's request,
    /// 2026-11-21), and the parts waiting for a new shell; not kept when
    /// the app quits.
    @Published var shellSplits: [String: ShellSplit] = [:]
    /// The part of a split Shells tab the keyboard is in.
    @Published var shellSplitFocus: [String: ShellPart] = [:]
    /// The number of the last shell launched for a part of a Shells tab
    /// (`CreateRequest.requestID`, #189): the host gives it back with the
    /// session it made, or with its refusal.
    var lastShellPartLaunch = 0
    /// A shell of a Shells tab's row being dragged to a part of it.
    @Published var draggedShell: String?

    // The browser (#76).
    /// ⌘L and ⌥⌘F ask the browser in front for its address field and its find bar.
    @Published var browserAddressRequest = 0
    @Published var browserFindRequest = 0
    /// What the user picked in a page to send an agent, while its sheet is open.
    @Published var pendingPick: BrowserPick?
    /// The item each of the user's groups of the strip shows, by the
    /// group's id (#127): a shell, a page, a diff, a file. What an agent's
    /// tab shows is its area's (`agentAreas`).
    /// Told by `front` only, as what is in front is (#178).
    var groupShown: [String: String] = [:] { willSet { if newValue != groupShown { front.objectWillChange.send() } } }
    /// Where each pane, and each part of an agent's area, is in the window,
    /// in its coordinates from the top left: a click finds its place here.
    var paneFrames: [PanePlace: CGRect] = [:]
    /// The reader that wrote each frame (`PaneFrameReader`).
    private var paneFrameWriters: [PanePlace: UUID] = [:]

    /// A place's frame, from its reader; nil when the reader goes, unless
    /// another has written it since.
    func setPaneFrame(_ frame: CGRect?, for place: PanePlace, by writer: UUID) {
        if let frame {
            paneFrames[place] = frame
            paneFrameWriters[place] = writer
        } else if paneFrameWriters[place] == writer {
            paneFrames[place] = nil
            paneFrameWriters[place] = nil
        }
        // For a test, which cannot click: the places a click finds.
        if let path = ProcessInfo.processInfo.environment["AGENTTERM_PANE_PLACES"] {
            try? paneFrames.keys.map { "\($0)" }.sorted().joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
    /// The tab of the user's own (Shells, Browser, Diffs, Files) whose
    /// closing, with all it holds, waits for the user's answer (#145).
    @Published var pendingGroupClose: String?
    /// The row picked in the list itself (#152): a folder, by its path, or a
    /// group of the user's own (Shells, Browser, Diffs, Files), by its id;
    /// until something else is picked. That row is marked, not the item
    /// the panes show in front.
    @Published var listPicked: String?
    /// Another Mac's pages, as its host last listed them (#147), what is
    /// waiting for its browser's answer, and a page it opened for this app
    /// to show once it is listed.
    var remoteTabs: [BrowserTabInfo] = []
    var remoteBrowserAsks: [Int: (BrowserResult) -> Void] = [:]
    var nextRemoteBrowserAsk = 1
    /// Those of them the app sent by itself, with what each asks: their
    /// refusal is said only as `BrowserRefusal` says (#210).
    var remoteBrowserAsksByItself: [Int: BrowserRequest] = [:]
    /// True from the connection to the other Mac closing until its host
    /// lists its pages again: the pages shown meanwhile are the ones it
    /// listed before, and what is asked of them is asked by the app itself,
    /// as the panes come back with the connection (#210).
    var remotePagesFromBefore = false
    var pendingRemotePage: String?
    /// The tab the element sent last was picked in.
    weak var lastPicked: BrowserTab?
    /// What each agent is told (Settings > Agents): the user's words by
    /// agent, and the default each is told without them, as the host says.
    @Published private(set) var agentPromptsCustom: [String: String] = [:]
    @Published private(set) var agentPromptsDefaults: [String: String] = [:]

    func setAgentPrompt(_ agent: String, _ text: String?) {
        connection?.send(.setAgentPrompt(agent: agent, text: text))
    }

    /// How the host starts shells (Settings > Shell), its login shell and
    /// the shells it has. Nil until the host has said.
    @Published private(set) var shellSettings: ShellSettings?
    @Published private(set) var loginShell = ""
    @Published private(set) var availableShells: [String] = []

    func setShellSettings(_ settings: ShellSettings) {
        connection?.send(.setShellSettings(settings))
    }
    var browserTabsPending = false
    /// How wide each tab's page is, by tab id, while it is shown as a
    /// device: an agent's area gives its page just that room.
    @Published var browserEmulation: [String: Int] = [:]

    /// Whether the Mac is kept awake while sessions run. Nil until the host
    /// has said, which an older host never does.
    @Published private(set) var keepAwake: Bool?

    /// Whether the host starts when the user logs in. Nil from a host that
    /// cannot be started that way, or that has not said yet.
    @Published private(set) var startAtLogin: Bool?
    /// What keeps the agents from opening shells although that is on (#58),
    /// as the host says it, and those of them the user has closed here.
    @Published private(set) var agentShellsFaults: [AgentShellsFault] = []
    @Published private var closedShellsFaults: Set<String> = []
    /// The ones to warn of: a fault that was closed is shown again only
    /// after it went away and came back.
    var shownShellsFaults: [AgentShellsFault] { agentShellsFaults.filter { !closedShellsFaults.contains($0.id) } }

    func dismiss(_ fault: AgentShellsFault) { closedShellsFaults.insert(fault.id) }

    private func took(_ faults: [AgentShellsFault]) {
        agentShellsFaults = faults
        closedShellsFaults.formIntersection(faults.map(\.id))
    }

    /// The schedules of the Mac on screen (#11), as its host keeps them.
    @Published private(set) var schedules: [Schedule] = []

    /// Each folder's git worktrees (#23, #33), as its host lists them.
    @Published private(set) var worktrees: [String: [WorktreeInfo]] = [:]
    /// The worktrees the host is making for sessions, and where each is at (#244).
    @Published private(set) var worktreesInProgress: [WorktreeInProgress] = []
    /// What became of the last worktree that was finished.
    @Published var worktreeSaid: String?

    func listWorktrees(_ folder: String) { connection?.send(.listWorktrees(folder: folder)) }
    func finishWorktree(_ worktree: WorktreeInfo, of folder: String, _ finish: WorktreeFinish, deleteBranch: Bool) {
        connection?.send(.finishWorktree(folder: folder, path: worktree.path, finish: finish, deleteBranch: deleteBranch))
    }

    func save(_ schedule: Schedule) { connection?.send(.saveSchedule(schedule)) }

    /// The schedule being made or changed in Settings > Schedules. Kept here
    /// rather than in the view: leaving Settings drops it.
    @Published var editingSchedule: Schedule?
    /// The pane of Settings: General each time Settings is opened.
    @Published var settingsTab = "general"

    /// The window's places, chosen in the bar at its left edge, as the
    /// iPhone's tabs are. The Inbox (#67), as History and Schedules, has
    /// what it shows in the middle; its items are opened in Sessions.
    enum Place: String { case sessions, inbox, history, schedules, settings }
    @Published private(set) var place = Place.sessions
    /// The conversation picked in History, shown in the middle of the window.
    @Published var historySelection: Conversation?
    /// The conversation picked in the side panel's History, in a sheet over
    /// Sessions.
    @Published var panelConversation: Conversation?

    /// Goes to a place, with its list shown. The place already shown hides
    /// its list, or shows it again.
    func show(_ place: Place, toggling: Bool = true) {
        if place == self.place {
            if toggling { showSidebar.toggle() } else { showSidebar = true }
            return
        }
        if place != .sessions {
            // What is typed there is not the terminal's.
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        if place == .settings { settingsTab = "general" }
        // A schedule half made is dropped when Schedules is left.
        if self.place == .schedules { editingSchedule = nil }
        self.place = place
        showSidebar = true
        hideNoticeOfTheSessionInFront()
    }
    func removeSchedule(_ id: String) { connection?.send(.removeSchedule(id: id)) }

    // MARK: What is done with a schedule and its runs (#47)

    /// Every schedule is held back.
    @Published private(set) var schedulesPaused = false
    /// What runs printed, as asked for, by the run's id; nil inside when
    /// nothing was kept of one.
    @Published private(set) var runOutputs: [String: String?] = [:]

    func runNow(_ schedule: Schedule) { connection?.send(.runSchedule(id: schedule.id)) }
    func stop(_ run: ScheduleOverview.Run) { connection?.send(.stopScheduleRun(id: run.schedule.id, at: run.run.at)) }
    func duplicate(_ schedule: Schedule) { connection?.send(.duplicateSchedule(id: schedule.id)) }
    func pauseSchedules(_ paused: Bool) { connection?.send(.pauseSchedules(paused)) }
    func loadOutput(of run: ScheduleOverview.Run) { connection?.send(.scheduleRunOutput(id: run.schedule.id, at: run.run.at)) }

    /// A schedule to start from: the folder in front, the first agent.
    func newSchedule() -> Schedule {
        let agent = agents.first { $0.path != nil }?.id ?? "claude"
        let folder = selectedFolder ?? folders.first?.path ?? ""
        return Schedule(name: "Every morning", agent: agent, folder: folder, prompt: "", when: .daily(hour: 9, minute: 0))
    }

    /// An agent's name for the user, its id when it is not known here.
    func agentName(_ id: String) -> String { agents.first { $0.id == id }?.name ?? AgentDetector.known.first { $0.id == id }?.name ?? id }

    /// The agents that finished, or wait for the user (#22), floating over
    /// the middle of the window (#225): a stack of ten at most, each under
    /// the host's number for it, to take it away when it is handled. One of
    /// an agent that is done goes by itself after its time; one that waits
    /// stays until it is opened, answered or dismissed. Told by the host
    /// since #66, which makes each notice for every device.
    @Published private(set) var floatingNotices = FloatingNotices(stays: FloatingNotices.stays(in: ProcessInfo.processInfo.environment)) {
        didSet { if floatingNotices.nextGoes != oldValue.nextGoes { waitForTheNextNoticeToGo() } }
    }

    /// Changes the stack, and tells the window only when it is another: the
    /// sessions are told often, and most of the time nothing goes.
    private func changeNotices(_ change: (inout FloatingNotices) -> Void) {
        var next = floatingNotices
        change(&next)
        if next != floatingNotices { floatingNotices = next }
    }

    /// Wakes when the next notice is due to go by itself.
    private var noticesTimer: Timer?

    private func waitForTheNextNoticeToGo() {
        noticesTimer?.invalidate()
        noticesTimer = nil
        guard let next = floatingNotices.nextGoes else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.letNoticesGo() }
        }
        // While a menu is open or the window is resized too.
        RunLoop.main.add(timer, forMode: .common)
        noticesTimer = timer
    }

    /// Those whose time has come go from the stack; they are still in the
    /// Inbox, unread, and no device is told anything.
    private func letNoticesGo() {
        noticesTimer = nil
        changeNotices { $0.expire(at: Date()) }
        // One that is due a moment later than the timer fired.
        if noticesTimer == nil { waitForTheNextNoticeToGo() }
    }

    /// The pointer came over a floating notice, or left it.
    func hover(notice id: UInt64, _ over: Bool) { changeNotices { $0.hover(id, over, at: Date()) } }

    /// This Mac's own Inbox of the Mac on show (#66): what it was told of,
    /// kept after it is read, for 30 days.
    @Published private(set) var inbox = InboxBook()
    let macNotifications = MacNotifications()

    private var inboxKey: String { "inbox-" + (remote?.id ?? "local") }

    func loadInbox() {
        if let data = UserDefaults.standard.data(forKey: inboxKey), let saved = MessageCoding.decode(InboxBook.self, from: data) {
            inbox = saved
            inbox.prune()
        } else {
            inbox = InboxBook()
        }
    }

    private func saveInbox() { UserDefaults.standard.set(MessageCoding.encode(inbox), forKey: inboxKey) }

    /// What the host told: into the Inbox, and floating over the window. A macOS
    /// notification once the host says its time has come (`alerted`). The
    /// session in front is no exception (the owner's decision, 2026-11-20):
    /// it is seen when the user does something, not by being in front.
    private func told(_ notice: Notice) {
        inbox.take([notice])
        saveInbox()
        guard notice.alerts, let agent = notice.agentNotice else { return }
        changeNotices { $0.show(agent, id: notice.id, at: Date()) }
        announce(agent)
    }

    /// Read out by VoiceOver when it appears: a notice that floats is not
    /// where its cursor is.
    private func announce(_ notice: AgentNotice) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.mainWindow else { return }
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: "\(notice.name) \(notice.why)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Time to show it as a macOS notification, in front or not, as on the
    /// iPhone at the same moment.
    private func alerted(_ id: UInt64) {
        guard notifyOnMac, let entry = inbox.entries.first(where: { $0.id == id }), !entry.read,
            entry.notice.handled == nil
        else { return }
        macNotifications.post(entry.notice, host: remote?.name ?? "this Mac")
    }

    /// Read here: read on every device.
    private func readHere(_ ids: [UInt64]) {
        guard !ids.isEmpty else { return }
        inbox.markRead(ids: ids)
        saveInbox()
        macNotifications.remove(ids)
        connection?.send(.readNotices(ids: ids))
    }

    /// Read on another device.
    private func readThere(_ ids: [UInt64]) {
        inbox.markRead(ids: ids)
        saveInbox()
        macNotifications.remove(ids)
        changeNotices { $0.remove(ids: ids) }
    }

    private func noticeHandled(_ id: UInt64, _ handled: Notice.Handled) {
        inbox.handled(id, handled)
        saveInbox()
        changeNotices { $0.remove(ids: [id]) }
        macNotifications.remove([id])
    }

    /// A macOS notification, in front or not (#66): a switch in Settings,
    /// on by default.
    @Published var notifyOnMac: Bool = UserDefaults.standard.object(forKey: "notifyOnMac") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notifyOnMac, forKey: "notifyOnMac")
            if notifyOnMac { macNotifications.askOnce() }
        }
    }

    /// A reply from a macOS notification, typed by the host only while the
    /// agent still asks what it answers.
    func answerNotice(session: SessionID, state: AgentState, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        connection?.send(.answer(session: session, to: state, text: text))
    }

    /// Dismissed from a macOS notification: handled on every device.
    func dismissNotice(_ id: UInt64) {
        inbox.markRead(id)
        saveInbox()
        connection?.send(.handleNotice(id: id, how: .dismissed))
    }

    /// Opens the session a notice is about.
    func open(_ notice: AgentNotice) {
        changeNotices { $0.remove(session: notice.session) }
        guard let session = sessions.first(where: { $0.id == notice.session }) else { return }
        // The session is in Sessions, wherever the window was.
        show(.sessions, toggling: false)
        select(session: session)
    }

    /// Dismissed on this Mac: handled on every device (#66).
    func dismissFloatingNotice(_ id: UInt64) {
        dismissNotice(id)
        changeNotices { $0.remove(ids: [id]) }
    }

    // MARK: The Inbox (#67)

    /// What needs the user on the Mac on show, the most pressing first.
    var inboxItems: [InboxItem] { Inbox.items(book: inbox, sessions: sessions, failures: failures) }
    /// The item picked in the Inbox's list.
    @Published private(set) var inboxPicked: String?

    /// The item shown in the middle: the one picked, or the first while
    /// none is, or the one picked is not there any more.
    var inboxShown: InboxItem? {
        let items = inboxItems
        return items.first { $0.id == inboxPicked } ?? items.first
    }

    /// Shows an item in the middle. Its session is not seen for that: it
    /// is when it is opened.
    func pick(_ item: InboxItem) {
        inboxPicked = item.id
        // Shown in the middle: read, here.
        if let entry = item.entry, !entry.read { readHere([entry.id]) }
    }

    func deleteReadInbox() {
        inbox.deleteRead()
        saveInbox()
    }

    func deleteAllInbox() {
        inbox.deleteAll()
        saveInbox()
    }

    /// The item after the one shown, or the first.
    func pickNextInboxItem() {
        guard let next = Inbox.item(after: inboxShown?.id, in: inboxItems) else { return }
        pick(next)
    }

    /// Opens the session of an item in Sessions, where it is seen.
    func openInSessions(_ item: InboxItem) {
        guard let id = item.notice?.session, let session = sessions.first(where: { $0.id == id }) else { return }
        show(.sessions, toggling: false)
        select(session: session)
    }

    // MARK: What a turn came to (#71)

    /// The last turn of each session's agent, as the host told it.
    @Published private(set) var turnResults: [SessionID: TurnResult] = [:]

    /// Opens the session with its folder's changes beside it.
    func openDiff(of item: InboxItem) {
        openInSessions(item)
        UserDefaults.standard.set("git", forKey: "rightPanelTab")
        showDiff = true
    }

    /// The next instruction for a done agent, typed into its session as
    /// the user would; refused by the host when the agent moved on.
    func continueTurn(of item: InboxItem, with text: String) {
        guard case .session(let info) = item.kind, let state = info.state, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        connection?.send(.answer(session: info.id, to: state, text: text))
    }

    func handOff(_ item: InboxItem) {
        guard case .session(let info) = item.kind else { return }
        requestHandoff(session: info)
    }

    /// Takes an item out of the Inbox without opening it, on every device:
    /// a done session is seen, a failure dismissed. A question stays until
    /// it is answered. The one after it is shown in its place.
    func dismiss(_ item: InboxItem) {
        guard item.canBeDismissed, let entry = item.entry else { return }
        if inboxShown?.id == item.id, let next = Inbox.item(after: item.id, in: inboxItems), next.id != item.id { pick(next) }
        // Deleted from this Mac's Inbox only (#66).
        inbox.delete(entry.id)
        saveInbox()
    }

    /// A notice hides by itself once its session is the one in front,
    /// however the user got there: its row, its tab, a shortcut (#60). In
    /// front means before the user's eyes: a session chosen in a window
    /// that is behind another app's counts once the app is used again. The
    /// host is told, so that the other devices hide theirs.
    private func hideNoticeOfTheSessionInFront() {
        guard place == .sessions, NSApp.isActive, let front = selectedSession else { return }
        changeNotices { $0.remove(session: front) }
        // What it said is read, on every device.
        readHere(inbox.unread(session: front))
        // Told again while the host still has it unseen (#67): the same
        // words said twice are two turns.
        guard let info = sessions.first(where: { $0.id == front }), let state = info.state, !state.isWorking,
            info.unseen == true || noticeSeenTold?.session != front || noticeSeenTold?.state != state
        else { return }
        noticeSeenTold = (front, state)
        connection?.send(.noticeSeen(session: front, state: state))
    }

    /// The last notice the host was told is seen, so it is told once.
    private var noticeSeenTold: (session: SessionID, state: AgentState)?

    /// The host of this Mac learns from it whether someone is at the Mac:
    /// another Mac's host is not told, since this Mac is not that one.
    private func tellWhetherInFront() {
        guard !isRemote else { return }
        connection?.send(.appInFront(NSApp.isActive))
    }

    func setStartAtLogin(_ on: Bool) {
        startAtLogin = on
        connection?.send(.setStartAtLogin(on))
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        connection?.send(.setKeepAwake(on))
    }

    /// The display too, only on power, and for how long. The host keeps
    /// them, so the iPhone shows the same.
    @Published private(set) var keepAwakeOptions = KeepAwakeOptions()

    func setKeepAwakeOptions(_ options: KeepAwakeOptions) {
        keepAwakeOptions = options
        connection?.send(.setKeepAwakeOptions(options))
    }

    /// How things are shown: the temperature's unit, diffs in one panel or
    /// two, changes as a list or a tree. The host keeps them, so a choice
    /// made here shows on the iPhone too, and the other way round. The views
    /// read them from this app's preferences, which are written here.
    @Published private(set) var display = DisplaySettings.stored()
    func setDisplay(_ change: (inout DisplaySettings) -> Void) {
        var settings = display
        change(&settings)
        settings = settings.checked
        guard settings != display else { return }
        display = settings
        settings.store()
        connection?.send(.setDisplaySettings(settings))
    }

    /// The host's settings, or, from a host that keeps none yet, the cue
    /// to hand it this app's.
    private func hostSent(display settings: DisplaySettings?) {
        if let settings {
            display = settings.checked
            display.store()
        } else {
            connection?.send(.setDisplaySettings(display))
        }
    }

    /// Which agent writes commit messages, and how it is asked. Kept by the host.
    @Published private(set) var commitWriter = CommitWriterSettings()

    func setCommitWriter(_ settings: CommitWriterSettings) {
        commitWriter = settings
        connection?.send(.setCommitWriter(settings))
    }

    /// The folders an agent is writing a commit message for right now.
    @Published private(set) var writingCommitMessage: Set<String> = []

    /// Asks an agent for the message of what is staged in the selected
    /// folder, or a submodule of it (#151). The host runs it; the answer
    /// lands in that one's message field.
    func writeCommitMessage(in folder: String? = nil) {
        guard let directory = folder ?? panelFolder, status == .connected, !writingCommitMessage.contains(directory) else { return }
        writingCommitMessage.insert(directory)
        connection?.send(.writeCommitMessage(path: directory))
    }

    func cancelCommitMessage(in folder: String? = nil) {
        guard let directory = folder ?? panelFolder, writingCommitMessage.contains(directory) else { return }
        connection?.send(.cancelCommitMessage(path: directory))
    }

    /// How this Mac is doing: processor, memory, network, heat, battery, uptime.
    /// Kept apart from this model, so that figures arriving every few
    /// seconds redraw only the view that shows them.
    let system = SystemStatsStore()

    /// The hosts of this Mac's SSH configuration, as the host read them.
    @Published private(set) var sshHosts: [String] = []

    // MARK: The agents' hooks and MCP server (#129)

    /// What each agent has of AgentTerm's in its own configuration, as the
    /// host found it; nil until it has said.
    @Published private(set) var agentSetup: AgentSetupReport?
    /// The onboarding, shown over the window: at once while what may be
    /// sent to the developer is not answered, whose question is one of its
    /// steps (#48, the owner's decision, 2026-11-21), whatever else.
    @Published var showOnboarding = Telemetry.shared.shouldAskAboutCrashReports
    /// Whether the onboarding was looked at in this run of the app: it is
    /// shown at most once a run, when an installed agent is not set up.
    private var onboardingChecked = false
    /// The user asked not to be shown the onboarding again.
    static let onboardingHiddenKey = "onboarding.hidden"
    var onboardingHidden: Bool {
        get { UserDefaults.standard.bool(forKey: Self.onboardingHiddenKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.onboardingHiddenKey) }
    }

    /// Asks the host again what each agent has.
    func refreshAgentSetup() {
        connection?.send(.agentSetupStatus)
    }

    /// Adds AgentTerm's hooks and MCP server to an agent's configuration,
    /// or every installed one's (nil), or takes them out: on this Mac's host
    /// only, which does it with the agents' own commands.
    /// On this Mac's host, or another Mac's, which runs the same (#155).
    func runAgentSetup(agent: String?, remove: Bool = false) {
        guard status == .connected else { return }
        connection?.send(.runAgentSetup(agent: agent, remove: remove))
    }

    /// The setup the host said: the onboarding is shown, once a run of the
    /// app, when an agent installed on this Mac misses something of
    /// AgentTerm's and the user did not ask not to be shown it.
    private func agentSetupSaid(_ report: AgentSetupReport) {
        agentSetup = report
        guard !onboardingChecked, !isRemote, report.busy.isEmpty else { return }
        onboardingChecked = true
        if report.needsSetup, !onboardingHidden, ProcessInfo.processInfo.environment["AGENTTERM_NO_ONBOARDING"] == nil { showOnboarding = true }
    }

    func refreshSSHHosts() {
        // A host from before 0.4.0 does not know the request, and would
        // answer with an error for the user to wonder about.
        guard hostVersion >= 6 else { return }
        connection?.send(.sshHosts)
    }

    /// The protocol version the running host speaks. Zero until it has said.
    private(set) var hostVersion = 0

    /// Opens `ssh <host>` in a new session.
    func connectSSH(_ host: String) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: nil)))
        connection?.send(.connectSSH(host: host, size: startingSize))
    }

    /// What is asked of each folder's remotes (#116): what the user asked
    /// for holds the folder, the fetch the app makes by itself holds
    /// nothing, and what is asked for meanwhile begins when it is over.
    @Published private var remoteWork = RemoteWork<() -> Void>()
    /// "push", "pull" or "fetch" while one the user asked for is under way
    /// in a folder.
    var syncing: [String: String] { remoteWork.busy }
    /// A first push that waits to be confirmed: it gives the branch an upstream.
    @Published var pendingFirstPush: FirstPush?

    struct FirstPush: Identifiable {
        let folder: String
        let branch: String
        let remote: String
        var id: String { folder + branch }
    }

    /// Pushes the selected folder's branch. A branch that follows nothing
    /// yet is asked about first, saying where it would go.
    func push() {
        guard let directory = panelFolder, let diff, let branch = diff.branch else { return }
        if diff.upstream == nil, let remote = diff.pushRemote {
            pendingFirstPush = FirstPush(folder: directory, branch: branch, remote: remote)
        } else {
            sync("push", in: directory, .gitPush(path: directory)) { GitActions.push(in: $0) }
        }
    }

    func pushConfirmed(_ push: FirstPush) {
        sync("push", in: push.folder, .gitPush(path: push.folder)) { GitActions.push(in: $0) }
    }

    /// Brings in what the upstream has: the way the repository is set up
    /// to, or by a merge or a rebase when one is asked for (#37).
    func pull(_ mode: GitActions.PullMode = .asSetUp) {
        guard let directory = panelFolder else { return }
        sync("pull", in: directory, .gitPull(path: directory, mode: mode.rawValue)) { GitActions.pull(in: $0, mode: mode) }
    }

    // MARK: Fetch and forced push (#37)

    /// What the last fetch no one asked for said when it failed, by
    /// folder: shown beside Fetch, not as an alert every few minutes.
    @Published private(set) var fetchProblems: [String: String] = [:]
    /// When each folder's remotes were last asked, by this app.
    private var fetchedAt: [String: Date] = [:]
    /// A forced push that waits to be confirmed, with what it would overwrite.
    @Published var pendingForcePush: ForcePush?
    /// The folder whose remote is being asked what a forced push would overwrite.
    @Published private(set) var askingForcePush: String?

    struct ForcePush: Identifiable {
        let folder: String
        let question: ForcePushQuestion
        /// The commit the upstream was at when it was looked at: the push
        /// is made only while it is still there.
        let lease: String
        var id: String { folder }
    }

    /// Asks the folder's remotes for what is new. `automatic` when no one
    /// asked: its failure is noted beside Fetch and interrupts no one.
    ///
    /// The one no one asked for holds no button (#116): Pull, Push and the
    /// rest can be asked for while it is under way, and begin when it is
    /// over.
    func fetch(automatic: Bool = false) {
        guard let directory = panelFolder else { return }
        let begin: () -> Void = { [weak self] in self?.beginFetch(in: directory, automatic: automatic) }
        if automatic {
            guard remoteWork.beginQuietFetch(in: directory) else { return }
        } else {
            switch remoteWork.ask("fetch", in: directory, keeping: begin) {
            case .refused: return
            case .kept:
                fetchedAt[directory] = Date()
                return
            case .begin: break
            }
        }
        fetchedAt[directory] = Date()
        begin()
    }

    private func beginFetch(in directory: String, automatic: Bool) {
        if isRemote {
            sendForDiff(.gitFetch(path: directory, automatic: automatic), in: directory)
            return
        }
        DispatchQueue.global(qos: automatic ? .utility : .userInitiated).async { [weak self] in
            let problem = GitActions.fetch(in: directory)
            DispatchQueue.main.async { self?.fetched(directory, problem: problem, automatic: automatic) }
        }
    }

    private func fetched(_ directory: String, problem: String?, automatic: Bool) {
        // What was asked for while the app fetched by itself begins now.
        var kept: (() -> Void)?
        if automatic { kept = remoteWork.quietFetchEnded(in: directory) } else { remoteWork.ended(in: directory) }
        if let problem {
            if automatic { fetchProblems[directory] = problem } else { notice = problem }
        } else {
            fetchProblems[directory] = nil
        }
        if !isRemote { refreshDiff() }
        kept?()
    }

    /// Fetches the folder that is shown when it is time to: the side panel
    /// open on a repository with a remote, the app in front, the setting
    /// on, and the last fetch longer ago than the interval.
    private func fetchIfDue() {
        guard display.fetchAutomatically, showDiff, NSApp.isActive, let directory = panelFolder, let diff, diff.isRepository,
            diff.upstream != nil || diff.pushRemote != nil, syncing[directory] == nil
        else { return }
        guard Date().timeIntervalSince(fetchedAt[directory] ?? .distantPast) >= DisplaySettings.fetchInterval else { return }
        fetch(automatic: true)
    }

    /// Asks what a forced push would overwrite, then asks the user.
    func requestForcePush() {
        guard let directory = panelFolder, let branch = diff?.branch, askingForcePush == nil else { return }
        if isRemote {
            // Asked of a Mac that is not connected, nothing would answer, and
            // the sync bar would stay held (#303).
            guard let connection else {
                notice = "\(macName) is not connected, so nothing was pushed."
                return
            }
            askingForcePush = directory
            connection.send(.gitForcePushPreview(path: directory))
            return
        }
        askingForcePush = directory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = GitActions.forcePushLoses(in: directory)
            DispatchQueue.main.async { self?.forcePushPreview(directory, branch: branch, upstream: found?.upstream, loses: found?.commits ?? [], at: found?.at) }
        }
    }

    private func forcePushPreview(_ directory: String, branch: String?, upstream: String?, loses: [String], at: String?) {
        guard askingForcePush == directory else { return }
        askingForcePush = nil
        guard let upstream, let at, let branch = branch ?? diff?.branch else {
            notice = ForcePushQuestion.couldNotAsk
            return
        }
        pendingForcePush = ForcePush(folder: directory, question: ForcePushQuestion(branch: branch, upstream: upstream, loses: loses), lease: at)
        if !isRemote { refreshDiff() }
    }

    func forcePushConfirmed(_ push: ForcePush) {
        let lease = push.lease
        sync("push", in: push.folder, .gitPush(path: push.folder, force: true, lease: lease)) { GitActions.push(in: $0, force: true, lease: lease) }
    }

    private func sync(_ what: String, in directory: String, _ message: ClientMessage, _ action: @escaping (String) -> String?) {
        let begin: () -> Void = { [weak self] in self?.beginSync(in: directory, message, action) }
        // Refused while something of the user's is under way, the buttons
        // being held then. Kept while the app asks the remotes by itself,
        // and begun when that is over (#116).
        if remoteWork.ask(what, in: directory, keeping: begin) == .begin { begin() }
    }

    private func beginSync(in directory: String, _ message: ClientMessage, _ action: @escaping (String) -> String?) {
        if isRemote {
            // The other Mac's git does it, and says when it is over.
            sendForDiff(message, in: directory)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let problem = action(directory)
            DispatchQueue.main.async {
                guard let self else { return }
                self.remoteWork.ended(in: directory)
                if let problem { self.notice = problem }
                self.refreshDiff()
                self.files.refresh()
            }
        }
    }

    /// True once the host has listed its sessions.
    var sessionsKnown = false
    /// The sessions whose earlier output is being sent, until all of it is here.
    @Published private(set) var replaying: Set<SessionID> = []

    /// True between the host's welcome and the connection closing.
    private var wasConnected = false
    /// True while the host is being stopped on purpose.
    private var stoppingHost = false

    /// The tab being dragged in the strip, from the moment it is picked up.
    var draggedTab: String?
    /// The folder being dragged in the list.
    var draggedFolder: String?

    /// A request to close many tabs that would end running sessions, and so
    /// waits to be confirmed.
    @Published var pendingCloseRequest: CloseRequest?

    /// Closing every tab but the one named. Nothing named closes them all.
    struct CloseRequest: Identifiable {
        /// The tab of the strip that stays, with all it holds (#127).
        var keepGroup: String?
        /// The pane whose strip it was asked from: only its tabs are closed
        /// (#69), what the user sees there. Nil for every tab of every pane.
        var pane: String?
        let id = UUID()
    }
    /// Every agent conversation on the Mac, as History lists them. `nil`
    /// while loading.
    @Published private(set) var history: [Conversation]?
    /// The conversations of the folder on show, as the side panel's History
    /// lists them: that folder's only. `nil` while loading.
    @Published private(set) var folderHistory: [Conversation]?
    /// The folder list on the left.
    @Published var showSidebar = UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSidebar, forKey: "showSidebar") }
    }
    /// The Git and History panel on the right.
    @Published var showDiff = UserDefaults.standard.object(forKey: "showSidePanel") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showDiff, forKey: "showSidePanel") }
    }
    @Published var showPairing = false
    @Published private(set) var lastError: String?
    /// Shown in an alert, for problems that are not tied to the launch screen.
    @Published var notice: String?
    /// Point size of the terminal text, for every session.
    @Published private(set) var terminalFontSize: Double = {
        let saved = UserDefaults.standard.double(forKey: "terminalFontSize")
        return AppModel.fontSizes.contains(saved) ? saved : AppModel.defaultFontSize
    }()
    static let fontSizes: ClosedRange<Double> = 9...24
    static let defaultFontSize: Double = 13

    /// The room the terminal has in the window, measured by the view.
    var terminalArea: CGSize = .zero
    /// The strip of tabs' height, as last shown: it is not there before the
    /// first session, which has less room than the launch screen once it is.
    var tabStripHeight: CGFloat = 37

    /// The grid a new session should start with: what fits the terminal's
    /// place in the window, so its first output is drawn for the right width.
    private var startingSize: TermSize {
        TerminalMetrics.grid(for: terminalArea, fontSize: terminalFontSize)
            ?? currentController?.naturalSize
            ?? TermSize(cols: 100, rows: 30)
    }

    /// The Files tab's tree and open file, for the selected folder.
    let files = FilesModel()
    /// The browser's tabs (#76).
    let browsers = BrowserModel()
    /// The browser's profiles, kept by this app.
    let profiles = BrowserProfiles()
    /// The search of the folder's files, in the Files tab (#45).
    let search = SearchModel()
    /// History's filters, search, transcripts and pins (#46).
    let historyStore = HistoryStore()
    /// The run whose output is on show.
    @Published var shownRun: ScheduleOverview.Run?

    /// Shows the search of the side panel's folder, by name (⌘P) or by
    /// text (⌘⇧F): in Sessions, the side panel shown, on its Files tab.
    func showSearch(_ mode: SearchModel.Mode) {
        if place != .sessions { show(.sessions, toggling: false) }
        showDiff = true
        UserDefaults.standard.set("files", forKey: "rightPanelTab")
        search.show(mode)
    }

    /// Devices that were paired with this Mac.
    @Published private(set) var devices: [DeviceInfo] = []
    /// The ways a device may reach this Mac, as its host last said.
    @Published private(set) var remoteWays: [RemoteWayState] = []
    /// The pairing code on show, while the pairing sheet is open.
    @Published private(set) var pairingCode: PairingCode?
    /// The device that used the code on show, to confirm it in the sheet.
    @Published private(set) var justPaired: DeviceInfo?
    /// The conversation being handed off, while its sheet is open.
    @Published var pendingHandoff: Conversation?

    /// Read by the browser's part (#76), which answers through it.
    private(set) var connection: AgentTermConnection?
    private var controllers: [SessionID: TerminalController] = [:]
    private var port = agenttermDefaultPort
    private var connectAttempts = 0
    private var launchedDaemon = false
    private var selectNextAttached = false
    /// What is being started and not shown yet: a conversation resumed, a
    /// handoff. The middle of the window says so until its session is.
    @Published private(set) var starting: String?

    private func beginStarting(_ what: String) {
        starting = what
        // Never for good: a session the host did not start says nothing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            if self?.starting == what { self?.starting = nil }
        }
    }
    private var diffTimer: Timer?
    /// Watches the folder the side panel shows, on this Mac.
    private var panelWatch: FolderWatch?
    private var panelWatched: String?

    /// Reads the changes again when the files of the folder shown change.
    private func watchPanelFolder() {
        let folder = isRemote ? nil : panelFolder
        guard folder != panelWatched else { return }
        panelWatched = folder
        panelWatch = nil
        guard let folder else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let paths = FolderWatch.paths(for: folder)
            DispatchQueue.main.async {
                guard let self, self.panelWatched == folder else { return }
                self.panelWatch = FolderWatch(paths: paths, queue: .main) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.showDiff, self.panelFolder == folder else { return }
                        self.refreshDiff()
                    }
                }
            }
        }
    }
    private var diffGeneration = 0
    private var historyGeneration = 0
    private var folderHistoryGeneration = 0
    private let foldersKey = "folders"
    private var pendingFolderSelection: String?

    init() {
        // For the question before quitting with unsaved changes (#298).
        AppDelegate.model = self
        if let value = ProcessInfo.processInfo.environment["AGENTTERM_PORT"].flatMap(UInt16.init) { port = value }
        // The Mac that was on screen last time is the one to come back to.
        if let last = UserDefaults.standard.string(forKey: Self.currentMacKey), let mac = remoteMacs.first(where: { $0.id == last }) {
            remote = mac
            files.reset(remote: { [weak self] message in self?.connection?.send(message) })
            search.reset(remote: { [weak self] message in self?.connection?.send(message) })
            // The tabs saved here are this Mac's.
            tabLayout = TabLayout()
            startOwnHost()
        }
        loadInbox()
        macNotifications.model = self
        connect()
        folderChanged()
        // History's reading, pins and searches are the host's, for this Mac too (#46).
        historyStore.send = { [weak self] message in self?.connection?.send(message) }
        historyStore.exported = { [weak self] path in
            // A transcript written out as a file opens as any file, in Sessions.
            self?.panelConversation = nil
            self?.show(.sessions, toggling: false)
            self?.files.open(path)
        }
        historyStore.deletedMany = { [weak self] said in self?.notice = said }
        historyStore.deleted = { [weak self] id in
            guard let self else { return }
            self.history?.removeAll { $0.id == id }
            self.folderHistory?.removeAll { $0.id == id }
            if self.historySelection?.id == id { self.historySelection = nil }
            if self.panelConversation?.id == id { self.panelConversation = nil }
        }
        // A file that comes to the front takes the diff's place there.
        files.$active.sink { [weak self] active in
            if active != nil {
                self?.diffInFront = false
                self?.browserInFront = nil
            }
            // After the value is set: `files.active` reads the new one then.
            if active != nil { DispatchQueue.main.async { self?.frontChanged() } }
        }.store(in: &observers)
        // The arrangement of the tabs follows the tabs that exist.
        $sessions.combineLatest(files.$documents, $diffTabs, $diff)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncTabs() }
            .store(in: &observers)
        browsers.$tabs
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.browserTabsChanged() }
            .store(in: &observers)
        wireBrowser()
        // A key or a click in the app: someone is at the Mac again, after a
        // device was used. A click in a terminal another device sized
        // takes it back for this Mac.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            self?.used(by: event)
            return event
        }
        // The SSH configuration may have been edited while the app was behind.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.refreshSSHHosts()
                self?.tellWhetherInFront()
                self?.hideNoticeOfTheSessionInFront()
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in self?.tellWhetherInFront() }
            .store(in: &observers)
        // Another Mac's folder is asked about on a timer; its host works the
        // changes out again only when its files changed. This Mac's own is
        // read again when its files change (`panelWatch`) (#21).
        diffTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // The remotes are asked every few minutes; looked at here
                // often, so that a folder just opened is asked soon.
                self.fetchIfDue()
                guard self.isRemote, self.showDiff, NSApp.isActive else { return }
                self.refreshDiff()
            }
        }
        // Changes made while the app was behind.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in if self?.isRemote == false, self?.showDiff == true { self?.refreshDiff() } }
            .store(in: &observers)
    }

    // MARK: Derived state

    var installedAgents: [AgentInfo] { agents.filter(\.isInstalled) }

    var currentController: TerminalController? { selectedSession.flatMap { controllers[$0] } }

    /// A session's terminal, shown in whichever pane holds it (#69).
    func controller(for id: SessionID) -> TerminalController? { controllers[id] }

    /// The diff's tab stays where it is, out of the front.
    func showingNoDiff() { diffInFront = false }

    /// What the host last said of whether someone is at the Mac: false once
    /// a device was used, until this app is.
    private var hostSaysMacInUse = true
    private var eventMonitor: Any?

    private func used(by event: NSEvent) {
        if !hostSaysMacInUse {
            // Said once: the host answers that the Mac is in use again.
            hostSaysMacInUse = true
            connection?.send(.used)
        }
        // A click in a pane puts the keyboard there (#69); in a page an
        // agent drives, it takes the page over (#76).
        if event.type == .leftMouseDown, let window = event.window, window.canBecomeMain, let content = window.contentView {
            var point = content.convert(event.locationInWindow, from: nil)
            if !content.isFlipped { point.y = content.bounds.height - point.y }
            paneClicked(at: point)
            pageClicked(at: point)
        }
        guard event.type == .leftMouseDown, let controller = currentController, foreignSizes[controller.session] != nil else { return }
        let terminal = controller.view
        guard event.window === terminal.window, terminal.bounds.contains(terminal.convert(event.locationInWindow, from: nil)) else { return }
        // Clicking in it is using it, as typing is.
        controller.claimSize()
    }

    /// A folder's sessions in the order of the tabs, so the list on the
    /// left and the strip of tabs agree, and arranging one arranges both.
    func sessions(in folder: Folder) -> [SessionInfo] { inTabOrder(sessions.filter { WorktreePath.belongs($0.cwd, to: folder.path) }) }

    func inTabOrder(_ list: [SessionInfo]) -> [SessionInfo] {
        let place = Dictionary(tabLayout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return list.enumerated().sorted { a, b in
            let pa = place[TabID.session(a.element)] ?? Int.max, pb = place[TabID.session(b.element)] ?? Int.max
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map(\.element)
    }

    /// Sessions started somewhere that is not one of the listed folders.
    var looseSessions: [SessionInfo] {
        let known = Set(folders.map(\.path))
        // A session in a worktree of a folder is that folder's (#23).
        return sessions.filter { !known.contains($0.cwd) && !known.contains(WorktreePath.project(of: $0.cwd) ?? "") }
    }

    /// Where a new session starts. Nil on another Mac with no folder picked:
    /// that Mac's host then starts it in its own home folder.
    var startingDirectory: String? { selectedFolder ?? (isRemote ? nil : HostEnvironment.homeDirectory) }
    var workingDirectory: String { startingDirectory ?? "the home folder" }

    // MARK: Connection

    /// Starts this Mac's host when the app opens on another Mac. Nothing
    /// else would: connecting to it is what starts it otherwise, and its
    /// phones and the other Macs reach this Mac through it all the same.
    private func startOwnHost() {
        guard let executable = DaemonLauncher.bundledExecutable else { return }
        let arguments = ["--port", String(port)]
        let port = port
        DispatchQueue.global(qos: .utility).async {
            guard DaemonLauncher.listener(onPort: port) == nil else { return }
            // Through launchd while Start at Login is on, as always.
            let item = LoginItem.forHost(executable: executable, arguments: arguments)
            guard case .spawned(let pid) = DaemonLauncher.startHost(executable: executable, arguments: arguments, loginItem: item).start else { return }
            // Only to take it off the system's books when it ends.
            DaemonLauncher.watch(pid) { _ in }
        }
    }

    /// The launch agent of this app's host, nil for an app with a state
    /// folder of its own.
    private func loginItem(_ executable: String) -> LoginItem? {
        LoginItem.forHost(executable: executable, arguments: ["--port", String(port)])
    }

    /// Starts this Mac's host, and watches it: how it ends is what the app
    /// says when it cannot be started, or keeps stopping. While Start at
    /// Login is on, launchd starts it (`DaemonLauncher.startHost`), so the
    /// host has one owner; the app learns from launchd how it ended.
    private func launchHost(_ executable: String) {
        launchFailure = nil
        launchedHostAnswered = false
        launchedHost = nil
        launchCount += 1
        let count = launchCount
        let arguments = ["--port", String(port)]
        let item = loginItem(executable)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (start, lastExit) = DaemonLauncher.startHost(executable: executable, arguments: arguments, loginItem: item)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.launchCount == count else {
                        if case .spawned(let pid) = start { DaemonLauncher.watch(pid) { _ in } }
                        return
                    }
                    // How the host launchd ran last ended: launchd started
                    // it again, or was about to.
                    if let lastExit { self.lastHostExit = DaemonLauncher.describe(exitStatus: lastExit, log: item?.log) }
                    switch start {
                    case .spawned(let pid): self.watchSpawned(pid)
                    case .launchd: if let item { self.watchLaunchd(item, count: count) }
                    case .running: if let item { self.watchLaunchd(item, count: count, startIfGone: executable) }
                    case .failed(let why): self.launchFailure = why
                    }
                }
            }
        }
    }

    private func watchSpawned(_ pid: pid_t) {
        launchedHost = pid
        DaemonLauncher.watch(pid) { [weak self] status in
            MainActor.assumeIsolated {
                guard let self, self.launchedHost == pid else { return }
                let how = DaemonLauncher.describe(exitStatus: status)
                self.lastHostExit = how
                // One that ended before it ever answered could not be
                // started: that is said at once, with its reason.
                if !self.launchedHostAnswered { self.launchFailure = how }
            }
        }
    }

    /// The same for a host launchd started, which is not this app's child:
    /// launchd is asked how it is doing until it answers. One that ended
    /// before it ever answered could not be started, and launchd would
    /// only try again every ten seconds: it is said at once, with its
    /// reason, and launchd is told to stop until Try Again.
    ///
    /// `startIfGone`: the host launchd was running when the app looked may
    /// have been the one that just died, not yet seen to end. Gone, it is
    /// started afresh rather than left to launchd's ten seconds.
    private func watchLaunchd(_ item: LoginItem, count: Int, look: Int = 1, startIfGone executable: String? = nil) {
        guard look <= 30 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let state = item.jobState()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.launchCount == count, !self.launchedHostAnswered else { return }
                    // Gone, and long enough after the start that launchd has
                    // run it: it ended. Status 0 too: a host that keeps
                    // dying does not run, and exits cleanly so launchd leaves it.
                    if let executable, state?.pid == nil {
                        self.launchHost(executable)
                        return
                    }
                    if let state, state.pid == nil, state.lastExitStatus != 0 || look >= 3 {
                        let how = DaemonLauncher.describe(exitStatus: state.lastExitStatus, log: item.log)
                        self.lastHostExit = how
                        self.launchFailure = how
                        DispatchQueue.global(qos: .utility).async { item.unload() }
                        return
                    }
                    self.watchLaunchd(item, count: count, look: look + 1, startIfGone: executable)
                }
            }
        }
    }

    private func connect() {
        let connection: AgentTermConnection
        if let remote {
            connection = AgentTermConnection(host: remote.host, port: remote.port, credential: .token(remote.token), clientName: Self.ownName, kind: .mac, security: .init(way: remote.way))
        } else {
            guard let token = try? HostEnvironment.loadOrCreateToken() else {
                status = .failed("Could not read the pairing token.")
                return
            }
            connection = AgentTermConnection(host: "127.0.0.1", port: port, token: token, clientName: "Mac", kind: .mac)
        }
        self.connection = connection
        files.isOnline = true
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.connectionChanged(state)
            }
        }
        // Only from the connection in use: one that was left for another
        // Mac may still have something on its way.
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.handle(message)
            }
        }
        connection.onOutput = { [weak self, weak connection] session, data in
            MainActor.assumeIsolated {
                guard let self, let connection, self.connection === connection else { return }
                self.controllers[session]?.feed(data)
            }
        }
        connection.connect()
    }

    // MARK: Other Macs

    /// The Macs this one is paired with, to be used from here.
    @Published private(set) var remoteMacs: [RemoteMac] = RemoteMacStore.load()
    /// The Mac whose sessions, folders and files are on screen. Nil: this one.
    @Published private(set) var remote: RemoteMac? {
        // Each Mac shown has its own Inbox here (#66).
        didSet { if oldValue?.id != remote?.id { loadInbox() } }
    }
    var isRemote: Bool { remote != nil }
    /// The name of the Mac on screen, for where "this Mac" would be wrong.
    var macName: String { remote?.name ?? "this Mac" }
    /// The sheet that pairs with another Mac, while it is open.
    @Published var showPairMac = false
    @Published private(set) var isPairingMac = false
    @Published var pairMacError: String?
    private var pairingConnection: AgentTermConnection?
    private static let currentMacKey = "currentMac"
    private static var ownName: String { Host.current().localizedName ?? "Mac" }

    /// Shows another Mac, or this one again (nil). What was on screen
    /// belongs to the Mac that is left and goes with it.
    /// - Parameter discardingChanges: Also with unsaved changes in the open
    ///   files, when the Mac they are on can no longer be used from here.
    func switchTo(_ mac: RemoteMac?, discardingChanges: Bool = false) {
        guard mac != remote else { return }
        guard discardingChanges || !files.hasUnsavedChanges else {
            // Their files are on the Mac that would be left.
            notice = "Save or discard the changes in the open files before switching to another Mac."
            return
        }
        let old = connection
        connection = nil
        old?.close()
        // The left Mac's notifications can no longer be answered from here (#301).
        macNotifications.removeAll(of: remote?.id ?? MacNotifications.thisMac)
        // What waited for the Mac left is answered, not said: the user
        // switched (#196).
        refuseRemoteBrowserAsks(macName: remote?.name ?? "the other Mac", tell: false)
        remotePagesFromBefore = false
        remote = mac
        UserDefaults.standard.set(mac?.id, forKey: Self.currentMacKey)
        forgetHostState()
        // Each Mac's tabs are its own: this Mac's are the ones saved here,
        // another Mac's come from its host. Not sent on, and not saved
        // over this Mac's.
        applyingHostLayout = true
        tabLayout = mac == nil ? Self.savedTabLayout() : TabLayout()
        applyingHostLayout = false
        // Each Mac's panes are kept here, apart (#69).
        workspaces = Self.savedWorkspaces(for: mac?.id)
        agentAreas = Self.savedAgentAreas(for: mac?.id)
        agentAreaFocus = [:]
        agentAreaAlone = [:]
        shownProject = ""
        // The browser is this Mac's: its tabs close while another Mac is
        // on show (#76).
        browsers.closeAll()
        remoteTabs = []
        pendingRemotePage = nil
        browserInFront = nil
        folders = []
        selectedFolder = nil
        diff = nil
        closeDiffTab()
        history = nil
        folderHistory = nil
        commitMessages = [:]
        isCommitting = false
        agents = []
        agentsLoaded = false
        accountUsage = [:]
        devices = []
        remoteWays = []
        otherHost = nil
        otherHostPID = nil
        lastError = nil
        pendingCommit = nil
        loadingDiffFile = false
        pendingSessionHandoff = nil
        remoteHandoffPlan = nil
        browseListing = nil
        files.reset(remote: mac == nil ? nil : { [weak self] message in self?.connection?.send(message) })
        search.reset(remote: mac == nil ? nil : { [weak self] message in self?.connection?.send(message) })
        connectAttempts = 0
        launchedDaemon = false
        status = .connecting
        connect()
    }

    /// Pairs with another Mac from the link its pairing window shows, and
    /// goes to it. The link holds a code that is traded for a token of
    /// this Mac's own.
    func pairMac(link: String) {
        guard !isPairingMac else { return }
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), let info = PairingInfo(url: url) else {
            pairMacError = "That is not a pairing link. On the other Mac, open Pair Device and copy the link under the code."
            return
        }
        pairMacError = nil
        isPairingMac = true
        let connection = AgentTermConnection(host: info.host, port: info.port, credential: .pairingCode(info.code), clientName: Self.ownName, kind: .mac, security: .init(way: info.way))
        pairingConnection = connection
        connection.onMessage = { [weak self, weak connection] message in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection else { return }
                switch message {
                case .paired(_, let token):
                    self.pairingConnection = nil
                    connection.close()
                    self.isPairingMac = false
                    let mac = RemoteMac(id: UUID().uuidString, name: info.name, host: info.host, port: info.port, token: token, way: info.way)
                    // Pairing again with a Mac replaces what was kept for it.
                    self.remoteMacs.removeAll { $0.host == mac.host && $0.port == mac.port }
                    self.remoteMacs.append(mac)
                    RemoteMacStore.save(self.remoteMacs)
                    self.showPairMac = false
                    self.switchTo(mac)
                case .error(let text, _):
                    self.pairMacError =
                        text == "invalid pairing code" ? "That link has expired or was already used. Show a new one on the other Mac and try again." : text
                default:
                    break
                }
            }
        }
        connection.onState = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.pairingConnection === connection, case .closed = state else { return }
                self.pairingConnection = nil
                self.isPairingMac = false
                if self.pairMacError == nil {
                    self.pairMacError = "Could not reach \(info.name). \(info.way.advice(device: "this Mac", mac: info.name))"
                }
            }
        }
        connection.connect()
    }

    func cancelPairingMac() {
        let connection = pairingConnection
        pairingConnection = nil
        connection?.close()
        isPairingMac = false
        pairMacError = nil
    }

    /// Forgets a paired Mac: its token is thrown away, and pairing again
    /// is the only way back to it.
    ///
    /// - Parameter discardingChanges: Also when it is on screen with unsaved
    ///   changes in its files: for a Mac that has already shut this one out.
    func forget(_ mac: RemoteMac, discardingChanges: Bool = false) {
        if remote?.id == mac.id, files.hasUnsavedChanges, !discardingChanges {
            // It would stay on screen, and no longer be one of the Macs to pick.
            notice = "Save or discard the changes in the open files before forgetting \(mac.name)."
            return
        }
        remoteMacs.removeAll { $0.id == mac.id }
        RemoteMacStore.save(remoteMacs)
        if remote?.id == mac.id { switchTo(nil, discardingChanges: true) }
    }

    /// What is known about the host that was connected, which the next
    /// one says again for itself.
    private func forgetHostState() {
        controllers.removeAll()
        // What was asked of that host gets no answer now: the sync bar is
        // not held for it (#303).
        askingForcePush = nil
        replaying = []
        sessionsKnown = false
        keepAwake = nil
        startAtLogin = nil
        took([])
        // The next host says its own; until then none of this one's shows.
        keepAwakeOptions = KeepAwakeOptions()
        commitWriter = CommitWriterSettings()
        schedules = []
        worktrees = [:]
        worktreesInProgress = []
        hostVersion = 0
        system.stats = nil
        sshHosts = []
        writingCommitMessage = []
        remoteWork.forgetAll()
        hostMatch = .same
        otherBuildOfHost = nil
        failures = []
        turnResults = [:]
        diffAnswersDue = [:]
        if pendingCommit != nil {
            // Whether git took it went with the connection. The message stays.
            pendingCommit = nil
            isCommitting = false
        }
        tabLayoutKnown = false
        sessions = []
        stopShellPartWaits()
        foreignSizes = [:]
        selectedSession = nil
    }

    private func connectionChanged(_ state: AgentTermConnection.State) {
        switch state {
        case .connecting:
            break
        case .connected:
            connectAttempts = 0
            status = .connected
            connection?.send(.agents(refresh: false))
            // Which program the host is can only be looked at on this Mac.
            if !isRemote { checkWhoseHost() }
        case .closed(let reason):
            // The host went away under a working connection, and not because
            // anyone asked it to stop: a host that stops as asked removes
            // its marker first, one that was killed or crashed cannot.
            // Another Mac going out of reach is not that.
            if wasConnected, !stoppingHost, !isRemote, HostMarker.exists(in: HostEnvironment.supportDirectory, port: port) {
                Telemetry.shared.recordProblem(.hostExitedUnexpectedly)
                let now = Date()
                hostDeaths = hostDeaths.filter { now.timeIntervalSince($0) < Self.deathWindow } + [now]
            }
            wasConnected = false
            stoppingHost = false
            connection = nil
            // What waited for the other Mac's browser cannot be answered
            // by it now: answered at once, and said (#196).
            if let remote {
                refuseRemoteBrowserAsks(macName: remote.name, tell: true)
                remotePagesFromBefore = true
            }
            files.connectionLost()
            search.connectionLost()
            historyStore.reset()
            forgetHostState()
            retryConnection(reason: reason)
        }
    }

    /// The daemon may simply not be running yet: start it, then keep trying
    /// for a few seconds before giving up.
    private func retryConnection(reason: String?) {
        if let remote {
            // Another Mac's host is not this app's to start. A few tries,
            // since most drops are over at once, then it is said.
            connectAttempts += 1
            guard connectAttempts <= 5 else {
                status = .failed(
                    "\(remote.name) cannot be reached\(reason.map { ": \($0)" } ?? ".") \((remote.way ?? .tailscale).advice(device: "this Mac", mac: remote.name)) AgentTerm has to be open there.")
                return
            }
            status = .connecting
            DispatchQueue.main.asyncAfter(deadline: .now() + (connectAttempts == 1 ? 0.5 : 2)) { [weak self] in
                guard let self, self.connection == nil, self.remote == remote else { return }
                self.connect()
            }
            return
        }
        // Broken means three times in sixty seconds: then it is not started
        // again by itself, and the user is told why, with Try Again.
        if hostDeaths.count >= Self.deathsThatBreak {
            recentDeaths = hostDeaths.count
            hostBroken = true
            status = .failed(brokenReason)
            // Nor by launchd, which would start it again ten seconds later.
            if let item = DaemonLauncher.bundledExecutable.flatMap(loginItem) {
                DispatchQueue.global(qos: .utility).async { if item.jobState()?.pid == nil { item.unload() } }
            }
            return
        }
        if !launchedDaemon, let executable = DaemonLauncher.bundledExecutable {
            launchedDaemon = true
            launchHost(executable)
        }
        if let launchFailure {
            // It ended before it ever answered: waiting longer will not help.
            status = .failed("The AgentTerm host could not be started: \(launchFailure).")
            return
        }
        connectAttempts += 1
        guard connectAttempts <= 20 else {
            status = .failed(
                DaemonLauncher.bundledExecutable == nil
                    ? "This copy of AgentTerm has no host program (agenttermd) next to it to start."
                    : "The AgentTerm host does not answer on port \(port)\(reason.map { ": \($0)" } ?? ".")")
            return
        }
        status = .connecting
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.connection == nil else { return }
            self.connect()
        }
    }

    func reconnect() {
        connectAttempts = 0
        launchedDaemon = false
        // The user asked: whatever happened before starts over, also for
        // the host, which counts the deaths it is told of too.
        hostDeaths = []
        if !isRemote { HostMarker.forgetDeaths(in: HostEnvironment.supportDirectory, port: port) }
        hostBroken = false
        launchFailure = nil
        status = .connecting
        connect()
    }

    private func handle(_ message: ServerMessage) {
        switch message {
        case .welcome(let version, _, let release, let revision):
            hostVersion = version
            tellWhetherInFront()
            refreshSSHHosts()
            refreshAgentSetup()
            // The folder's worktrees were forgotten with the last host
            // (#215), and the host says them only when asked.
            if let selectedFolder { listWorktrees(selectedFolder) }
            hostMatch = ProtocolMatch(host: version)
            otherBuildOfHost = hostMatch == .same ? Self.otherBuild(release: release, revision: revision) : nil
            if hostMatch != .same { Telemetry.shared.record(.versionMismatch(hostIsOlder: hostMatch == .hostOlder)) }
            // Said of the host that was there before, an older one: over
            // once a host of this release answers (#214, principle 3).
            if hostMatch == .same, notice == HostErrorWords.olderHost { notice = nil }
            wasConnected = true
            hostBroken = false
            // The host the app started, itself or through launchd, is the
            // one that answers.
            launchedHostAnswered = true
            // A host that is lost later is started again: until 0.6.0 this
            // stayed set, and only the first host that was lost ever was.
            launchedDaemon = false
            // This app shows the browser of its own Mac (#76).
            announceBrowser()
        case .sessions(let list):
            sessionsKnown = true
            sessions = list
            turnResults = turnResults.filter { id, _ in list.contains { $0.id == id } }
            browsers.sessionsChanged(list)
            if isRemote { browsers.mirror(remoteTabs, sessions: list) }
            changeNotices { $0.keep { shown in list.contains { $0.id == shown.session && $0.state == shown.state } } }
            // Pick up sessions that were already running before this window opened.
            for info in list where controllers[info.id] == nil {
                connection?.send(.attach(session: info.id, size: info.size))
            }
        case .agents(let list):
            agents = list
            agentsLoaded = true
        case .startAtLogin(let on):
            startAtLogin = on
        case .agentShellsFaults(let faults):
            took(faults)
        case .turnResult(let session, let result):
            turnResults[session] = result
        case .noticeSeen:
            // Seen on another device: its notice is handled, which the host
            // says on its own (`noticeHandled`).
            break
        case .schedules(let list):
            schedules = list
        case .schedulesPaused(let paused):
            schedulesPaused = paused
        case .scheduleRunOutput(let id, let at, let text):
            runOutputs[ScheduleOverview.Run.id(schedule: id, at: at)] = .some(text)
        case .worktrees(let folder, let list):
            worktrees[folder] = list
        case .worktreesInProgress(let list):
            worktreesInProgress = list
        case .filesFound, .textFound, .searchEnded:
            search.handle(message)
        case .historyOlder, .conversationRead, .historyFound, .historySearchEnded, .conversationDeleted, .conversationsDeleted, .conversationExported:
            historyStore.handle(message, folderPath: panelFolder)
        case .worktreeFinished(_, _, let said):
            worktreeSaid = said
        case .macInUse(let inUse):
            hostSaysMacInUse = inUse
        case .browserAnswer(let id, let result):
            // What the other Mac's browser answered (#147).
            remoteBrowserAnswered(id: id, result: result)
        case .agentShellResult, .agentBrowserResult:
            // For `agenttermd mcp`.
            break
        case .pushState:
            // For the iPhone (#66): a Mac is not told through Apple.
            break
        case .noticeLog(let list):
            inbox.take(list, log: true)
            saveInbox()
            macNotifications.remove(list.filter { $0.handled != nil || $0.read == true }.map(\.id))
            // Read here while the host was not reached.
            let unsaid = inbox.readHere(notTold: list)
            if !unsaid.isEmpty { connection?.send(.readNotices(ids: unsaid)) }
        case .notice(let notice):
            told(notice)
        case .noticeAlert(let id):
            alerted(id)
        case .noticesRead(let ids):
            readThere(ids)
        case .noticeHandled(let id, let handled):
            noticeHandled(id, handled)
        case .browserCall(let id, let agent, let request):
            // An agent, or a device, asks the browser this app shows (#76).
            answerBrowser(id: id, agent: agent, request: request)
        case .browserTabs(let list):
            // This Mac's own are this app's, which said them; another Mac's
            // are shown here as its host lists them (#147).
            guard isRemote else { break }
            remotePagesFromBefore = false
            remoteTabs = list
            browsers.mirror(list, sessions: sessions)
            if let wanted = pendingRemotePage, let tab = browsers.tab(id: wanted) {
                pendingRemotePage = nil
                selectTab(id: tab.tabID)
            }
        case .agentPrompts(let custom, let defaults):
            agentPromptsCustom = custom
            agentPromptsDefaults = defaults
        case .shellSettings(let settings, let login, let shells):
            shellSettings = settings
            loginShell = login
            availableShells = shells
        case .browserFrame(let tab, let jpeg, let width, let height):
            // This app sends them for this Mac's pages; another Mac's
            // come here to be shown (#147).
            guard isRemote, let page = browsers.tab(id: tab), let image = NSImage(data: jpeg) else { break }
            page.remoteFrame = (image, width, height)
        case .keepAwake(let on):
            keepAwake = on
        case .keepAwakeOptions(let options):
            keepAwakeOptions = options
        case .commitWriter(let settings):
            commitWriter = settings
        case .displaySettings(let settings):
            hostSent(display: settings)
        case .commitMessage(let path, let message):
            writingCommitMessage.remove(path)
            // The agent's answer is a draft: it goes in the field, to be
            // read and changed before anything is committed.
            if let message { commitMessages[path] = message }
        case .sshHosts(let list):
            sshHosts = list
        case .agentSetup(let report):
            agentSetupSaid(report)
        case .systemStats(let stats):
            system.stats = stats
        case .tabLayout(let layout):
            let first = !tabLayoutKnown
            tabLayoutKnown = true
            if first, layout.order.isEmpty, !tabLayout.order.isEmpty {
                // A host that has none yet takes the one saved here.
                connection?.send(.setTabLayout(tabLayout))
            } else {
                applyingHostLayout = true
                tabLayout = layout
                applyingHostLayout = false
            }
            // Outside the guard: what this window adds or drops is sent on.
            syncTabs()
        case .folders(let list):
            folders = list.map(Folder.init)
            // A diff of a folder that is no longer listed has nowhere to go back to.
            if let tab = diffTab, !list.contains(tab.folder) { closeDiffTab() }
            if selectedFolder == nil || !list.contains(selectedFolder ?? "") { selectedFolder = list.first }
            migrateLocalFolders(known: list)
        case .attached(let info, let request):
            if controllers[info.id] == nil { controllers[info.id] = makeController(for: info.id) }
            // What follows is the session's earlier output, until `replayed`.
            controllers[info.id]?.beginReplay(size: info.size)
            replaying.insert(info.id)
            if !sessions.contains(where: { $0.id == info.id }) { sessions.append(info) }
            // The shell launched for a part of a Shells tab, known by its
            // request, before it is put in front below (#189).
            if let request { shellPartLaunched(request: request, session: info) }
            if selectNextAttached || selectedSession == nil {
                // A session that was just started comes to the front, also
                // when a file, the diff or a page of the browser was showing
                // (BROWSER-33: the page stayed in front, the session unseen).
                if selectNextAttached {
                    files.active = nil
                    diffInFront = false
                    browserInFront = nil
                    // Started from the header, a menu or History: the
                    // session is looked at in Sessions, wherever the window was.
                    show(.sessions, toggling: false)
                }
                selectNextAttached = false
                selectedSession = info.id
                starting = nil
            }
        case .replayed(let id):
            replaying.remove(id)
            controllers[id]?.endReplay()
        case .resized(let id, let size, let driver, let by):
            if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].size = size }
            guard let controller = controllers[id] else { return }
            controller.hostResized(to: size, driver: driver)
            foreignSizes[id] = controller.foreignSize
            sizeDrivers[id] = driver ? nil : by
        case .exited(let id, _):
            controllers[id] = nil
            foreignSizes[id] = nil
            sessions.removeAll { $0.id == id }
            if selectedSession == id {
                // What its pane shows next, the tab before it, comes to the
                // front: not a session of another pane or project (#69).
                syncTabs()
                adoptFocusedFront()
            }
        case .error(let text, let request):
            starting = nil
            // A launch refused brings nothing in front: the next session
            // someone else starts (an agent's shell, a schedule, a device)
            // is not taken for it, and takes neither the front nor the
            // keyboard (#299).
            selectNextAttached = false
            // The part waiting for the launch this refuses waits no more, and
            // what failed is said below; the other parts still wait (#189).
            if let request { stopShellPartWait(request: request) }
            if isRemote, text == "invalid token", let mac = remote {
                // The other Mac took this one off its paired devices. What
                // was not saved there cannot be saved any more.
                forget(mac, discardingChanges: true)
                notice = "\(mac.name) removed this Mac from its paired devices. Pair with it again to use it from here."
                return
            }
            lastError = text
            if isRemote {
                // On another Mac git and the files answer through the host:
                // what waited for the answer is over. A commit is not: it
                // waits for its own end, `gitCommitted` (#302), since this
                // error may be another request's.
                files.requestFailed()
            }
            if text == "malformed message" { writingCommitMessage = [] }
            // A host of an earlier release that could not read something:
            // the banner already says it is one, with Restart Host, and
            // stays for as long as that is so (#214). Not said twice.
            if text == "malformed message", hostMatch == .hostOlder { return }
            // Always said, where the user is looking (#66): never only kept.
            notice = HostErrorWords.words(for: text)
        case .pairingCode(let code, let expiresAt):
            pairingCode = PairingCode(code: code, expiresAt: expiresAt)
        case .remoteWays(let ways):
            remoteWays = ways
        case .devices(let list):
            // A device that appears while a code is on show used that code.
            if pairingCode != nil, let new = list.first(where: { device in !devices.contains { $0.id == device.id } }) {
                justPaired = new
                pairingCode = nil
            }
            devices = list
        case .accountUsage(let list):
            accountUsage = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { $1 })
        case .gitBranches(let path, let list):
            if path == panelFolder { branches = list }
        case .gitLastCommit(let path, let last):
            guard path == panelFolder, let wanted = lastCommitWanted else { break }
            lastCommitWanted = nil
            if let last { wanted(last) } else { notice = LastCommit.noneYet }
        case .gitStashes(let path, let list):
            if path == panelFolder { stashes = list }
        case .gitStashShow(_, let hash, let files):
            stashFiles[hash] = files ?? []
        case .gitLog(let path, let branch, let skip, let list, let more):
            if path == panelFolder, branch == commitsBranch { took(list, skip: skip, more: more) }
        case .gitShow(_, let hash, let details):
            if let details { commitDetails[hash] = details } else if let commit = commits.first(where: { $0.hash == hash }) { commitDetails[hash] = CommitDetails(commit: commit) }
        case .gitFetched(let path, let problem, let automatic):
            fetched(path, problem: problem, automatic: automatic)
        case .gitForcePushPreview(let path, let upstream, let loses, let at):
            forcePushPreview(path, branch: nil, upstream: upstream, loses: loses, at: at)
        case .diff(let path, let snapshot):
            // Only asked for on another Mac: this Mac's changes are read
            // from its own disk.
            guard isRemote else { break }
            let due = max((diffAnswersDue[path] ?? 0) - 1, 0)
            diffAnswersDue[path] = due == 0 ? nil : due
            // Something was done inside a submodule of the folder on show:
            // what the folder says of it is read again (#44).
            if let panelFolder, path.hasPrefix(panelFolder + "/") { refreshDiff() }
            guard path == panelFolder else { break }
            diffGeneration += 1
            apply(snapshot, to: path)
        case .diffFile(let path, let file):
            loadingDiffFile = false
            guard isRemote else { break }
            for tab in diffTabs where tab.folder == path && tab.commit == nil {
                if let file {
                    if file.path == tab.file.path, file.isStaged == tab.file.isStaged, file != tab.file {
                        updateDiff(tab.tabID, to: OpenDiff(folder: path, file: file, inSubmodule: tab.inSubmodule))
                    }
                } else if tab.tabID == diffTab?.tabID {
                    closeDiffTab(tab.tabID)
                }
            }
        case .gitCommitted(let path, let problem):
            // The end of the commit asked of another Mac (#302): its message
            // goes only once git took it.
            guard isRemote, pendingCommit == path else { break }
            pendingCommit = nil
            isCommitting = false
            if problem == nil {
                commitMessages[path] = nil
                amending[path] = nil
                files.refresh()
            }
        case .gitSynced(let path):
            remoteWork.ended(in: path)
        case .history(let path, let conversations):
            guard isRemote else { break }
            if let session = pendingSessionHandoff, path == session.cwd {
                pendingSessionHandoff = nil
                let own = conversations.filter { $0.agent == agentID(of: session) }
                if let found = own.first(where: { $0.sessionID == session.conversationID })
                    ?? own.first(where: { $0.updatedAt >= session.createdAt.addingTimeInterval(-5) })
                {
                    requestHandoff(found)
                } else {
                    notice = HandoffWords.noConversation(session.title)
                }
            }
            // Every conversation is what History asks for; the folder on
            // show's, the side panel's History.
            if path == nil, history != conversations { history = conversations }
            if let path, path == panelFolder, folderHistory != conversations { folderHistory = conversations }
        case .directory(let listing):
            browseListing = listing
        case .handoffPlan(let id, let prompt):
            remoteHandoffPlan = RemoteHandoffPlan(id: id, prompt: prompt)
        case .files, .file, .fileCreated, .fileSaved:
            if case .files(let path, let entries) = message, repositoriesAsked.remove(path) != nil {
                repositories[path] = entries.filter { $0.isDirectory && $0.isRepository == true }.map(\.path).sorted()
            }
            files.handle(message)
        case .failures(let list):
            failures = list
        case .paired, .replaying:
            break
        }
    }

    /// Keys typed in a terminal go only into a connection that is up: one
    /// still connecting would keep them and send them later, out of turn.
    /// They are dropped, and that is said once until it is up again (#280).
    private func type(_ data: Data, to id: SessionID) {
        guard status == .connected, let connection else {
            if !saidKeysDropped {
                saidKeysDropped = true
                notice = ComposeWords.keysNotSent(remote?.name ?? "The host")
            }
            return
        }
        saidKeysDropped = false
        connection.sendInput(data, to: id)
    }
    private var saidKeysDropped = false

    private func makeController(for id: SessionID) -> TerminalController {
        let controller = TerminalController(session: id, fontSize: terminalFontSize)
        controller.setLooks(cursor: terminalCursor, blinks: cursorBlinks, scrollback: scrollbackLines)
        controller.onInput = { [weak self] data in self?.type(data, to: id) }
        controller.onResize = { [weak self] size in self?.connection?.send(.resize(session: id, size: size)) }
        controller.onClaim = { [weak self] size in self?.connection?.send(.takeControl(session: id, size: size)) }
        // Files dropped or pasted on it, a picture's ⌘V sent as Control V
        // (#160); this Mac's sessions only.
        if let view = controller.view as? FileTakingTerminalView {
            view.takesFiles = !isRemote
            view.refused = { [weak self] why in self?.notice = why }
        }
        return controller
    }

    // MARK: Actions

    /// Whether a session can be started now. While the app is not
    /// connected to the host it cannot: the user is told at once why, and
    /// nothing waits for a session that will not come (#202, principle 3).
    /// Every way of starting one asks this first: File > New Shell and New
    /// <agent>, the menu bar's, a Shells tab's part, a worktree, SSH,
    /// resuming, a handoff.
    func canStartSessions() -> Bool {
        guard status == .connected else {
            notice = StateWords.notStarted(macName)
            return false
        }
        return true
    }

    /// Starts an agent, or a plain shell when `agent` is nil, in the selected
    /// folder. `request`, for a shell launched for a part of a Shells tab,
    /// comes back with the session or the host's refusal (#189).
    func launch(_ agent: AgentInfo?, request: Int? = nil) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        let size = startingSize
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.create(CreateRequest(command: agent?.id, cwd: startingDirectory, title: agent?.name, size: size, requestID: request)))
    }

    /// Starts a shell for an agent (#127), from its group's row: in its
    /// folder, under it, and the agent sees and uses it as one it opened
    /// itself.
    func newShell(besideAgent agentTab: String) {
        guard canStartSessions(), let agent = session(forTab: agentTab), agent.agent != nil else { return }
        lastError = nil
        selectNextAttached = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: nil)))
        connection?.send(.create(CreateRequest(cwd: agent.cwd, size: startingSize, openedBy: agent.id)))
    }

    /// Starts an agent, or a shell, in a new git worktree of the selected
    /// folder, on a branch of its own (#23). With changes not committed, the
    /// user is asked first: the agent there will not see them.
    /// From the worktree bar's sheet (#43) the branch is named and the
    /// branch it starts from picked; the sheet says what the question asks.
    func launchInWorktree(_ agent: AgentInfo?, branch: String? = nil, from: String? = nil, confirmed: Bool = false) {
        guard canStartSessions(), let folder = selectedFolder else { return }
        if !confirmed, let diff, !(diff.staged.isEmpty && diff.unstaged.isEmpty) {
            worktreeQuestion = agent.map { .agent($0) } ?? .shell
            return
        }
        lastError = nil
        selectNextAttached = true
        Telemetry.shared.record(.sessionStart(agent: .init(id: agent?.id)))
        connection?.send(.createInWorktree(request: CreateRequest(command: agent?.id, cwd: folder, title: agent?.name, size: startingSize), branch: branch, from: from))
    }

    enum WorktreeLaunch: Equatable {
        case agent(AgentInfo)
        case shell
    }

    // MARK: An agent that is not installed (#50)

    /// How to install the agent whose button in the header was pressed,
    /// while it is not installed: shown in a sheet.
    @Published var installGuide: AgentInstallGuide?
    /// The agents were looked for again from the guide: what was found is said there.
    @Published private(set) var lookedForAgentsAgain = false

    func showInstallGuide(for agent: AgentInfo) {
        lookedForAgentsAgain = false
        installGuide = AgentInstallGuide.forAgent(agent.id, name: agent.name)
    }

    /// A shell in the home folder with the install command typed in and not
    /// run: the user reads it there and presses Return, or does not. The
    /// app runs nothing it fetched by itself (CLAUDE.md, principle 2).
    func installInNewShell(_ guide: AgentInstallGuide) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        installGuide = nil
        connection?.send(.create(CreateRequest(command: nil, cwd: isRemote ? nil : HostEnvironment.homeDirectory, title: guide.title, size: startingSize, typed: guide.command)))
    }

    /// Has the host look for the agents again, once one may have been installed.
    func lookForAgentsAgain() {
        lookedForAgentsAgain = true
        refreshAgents()
    }
    /// Asked before a worktree is made while the folder has changes.
    @Published var worktreeQuestion: WorktreeLaunch?

    /// Makes the terminal text larger or smaller, or default when `delta` is nil.
    func changeFontSize(by delta: Double?) {
        let wanted = delta.map { terminalFontSize + $0 } ?? Self.defaultFontSize
        let size = min(max(wanted, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != terminalFontSize else { return }
        terminalFontSize = size
        UserDefaults.standard.set(size, forKey: "terminalFontSize")
        controllers.values.forEach { $0.setFontSize(size) }
    }

    // MARK: How the terminals look (Settings > Shell, this Mac's)

    /// The font picked, by its PostScript name; nil for the system's
    /// monospaced font.
    @Published private(set) var terminalFontName: String? = {
        let name = UserDefaults.standard.string(forKey: "terminalFontName")
        TerminalStyle.fontName = name
        return name
    }()
    @Published private(set) var terminalCursor = UserDefaults.standard.string(forKey: "terminalCursor").flatMap(TerminalCursor.init) ?? .block
    @Published private(set) var cursorBlinks = UserDefaults.standard.object(forKey: "cursorBlinks") as? Bool ?? true
    /// How far back a terminal scrolls, in lines.
    @Published private(set) var scrollbackLines = UserDefaults.standard.object(forKey: "scrollbackLines") as? Int ?? TerminalController.scrollbackLines
    static let scrollbackChoices = [5_000, 10_000, 20_000, 50_000, 100_000]

    /// The monospaced fonts of the Mac, by PostScript name and the name
    /// shown, those of their families' regular weight.
    static var monospacedFonts: [(name: String, shown: String)] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.compactMap { family in
            guard let members = manager.availableMembers(ofFontFamily: family),
                let regular = members.first(where: { ($0[1] as? String) == "Regular" }) ?? members.first,
                let name = regular[0] as? String, let font = NSFont(name: name, size: 13), font.isFixedPitch
            else { return nil }
            return (name, family)
        }
    }

    func setTerminalFont(_ name: String?) {
        terminalFontName = name
        UserDefaults.standard.set(name, forKey: "terminalFontName")
        TerminalStyle.fontName = name
        // The cells change size: each terminal gets the font again, and so
        // the grid that fits.
        controllers.values.forEach { $0.setFontSize(terminalFontSize) }
    }

    func setTerminalLooks(cursor: TerminalCursor? = nil, blinks: Bool? = nil, scrollback: Int? = nil) {
        if let cursor { terminalCursor = cursor }
        if let blinks { cursorBlinks = blinks }
        if let scrollback { scrollbackLines = scrollback }
        UserDefaults.standard.set(terminalCursor.rawValue, forKey: "terminalCursor")
        UserDefaults.standard.set(cursorBlinks, forKey: "cursorBlinks")
        UserDefaults.standard.set(scrollbackLines, forKey: "scrollbackLines")
        controllers.values.forEach { $0.setLooks(cursor: terminalCursor, blinks: cursorBlinks, scrollback: scrollbackLines) }
    }

    func close(_ session: SessionID) {
        connection?.send(.kill(session: session))
    }

    /// A session the user asked to end, until that is confirmed. Only one
    /// at work is asked about (`SessionInfo.isBusy`): ending it stops an
    /// agent in the middle of its turn, or a command; a shell at its prompt
    /// or a done agent ends at once.
    @Published var pendingEnd: SessionInfo?

    func requestEnd(_ session: SessionID) {
        guard let info = sessions.first(where: { $0.id == session }) else { return }
        if info.isBusy { pendingEnd = info } else { close(session) }
    }

    func takeControl() {
        currentController?.claimSize()
    }

    func refreshAgents() {
        agentsLoaded = false
        connection?.send(.agents(refresh: true))
    }

    func select(session: SessionInfo) {
        listPicked = nil
        files.active = nil
        diffInFront = false
        browserInFront = nil
        // Already the one in front, as the rest of the app sees it, while
        // its pane is not: it comes to the front there all the same (#69).
        if selectedSession == session.id { frontChanged() }
        selectedSession = session.id
        if let project = WorktreePath.project(of: session.cwd), folders.contains(where: { $0.path == project }) {
            selectedFolder = project
            shownWorktree = session.cwd
        } else if folders.contains(where: { $0.path == session.cwd }) {
            selectedFolder = session.cwd
            shownWorktree = nil
        }
    }

    func addFolder() {
        if isRemote {
            browseListing = nil
            showBrowseFolders = true
            browse(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose project folders to work in"
        guard panel.runModal() == .OK else { return }
        // The host owns the list, so other devices see the same folders.
        for url in panel.urls { connection?.send(.addFolder(path: url.path)) }
        if let first = panel.urls.first { pendingFolderSelection = first.standardizedFileURL.path }
    }

    func remove(_ folder: Folder) {
        connection?.send(.removeFolder(path: folder.path))
    }

    /// Adds folders dropped on the list, from the Finder for one.
    func addFolders(_ urls: [URL]) {
        // What is dropped is on this Mac's disk, not on the one on screen.
        guard !isRemote else { return }
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for url in folders { connection?.send(.addFolder(path: url.path)) }
        if let first = folders.first { pendingFolderSelection = first.standardizedFileURL.path }
    }

    /// Puts a folder just before another in the list, or last. The host
    /// owns the list, so the phones show the same order.
    func moveFolder(_ path: String, before target: String?) {
        guard path != target else { return }
        connection?.send(.moveFolder(path: path, before: target))
    }

    /// Moves a folder one place up (-1) or down (+1).
    func moveFolder(_ folder: Folder, by offset: Int) {
        guard let index = folders.firstIndex(of: folder), folders.indices.contains(index + offset) else { return }
        // Down: before the one after the next, or last.
        let target = offset < 0 ? folders[index - 1].path : (folders.indices.contains(index + 2) ? folders[index + 2].path : nil)
        moveFolder(folder.path, before: target)
    }

    /// Earlier builds kept the folder list in this app's preferences. Hand
    /// those folders to the host once.
    private func migrateLocalFolders(known: [String]) {
        if let pending = pendingFolderSelection, known.contains(pending) {
            pendingFolderSelection = nil
            selectedFolder = pending
        }
        guard let saved = UserDefaults.standard.stringArray(forKey: foldersKey) else { return }
        UserDefaults.standard.removeObject(forKey: foldersKey)
        for path in saved where !known.contains(path) { connection?.send(.addFolder(path: path)) }
    }

    // MARK: Changes

    private func folderChanged() {
        closeGitQuestions()
        diff = nil
        watchPanelFolder()
        if let selectedFolder { listWorktrees(selectedFolder) }
        // The diff tab stays: it belongs to its own folder, not to the one on show.
        files.setRoot(panelFolder)
        search.setRoot(panelFolder)
        historyStore.folderChanged()
        refreshDiff()
        folderHistory = nil
        refreshHistory(ofFolder: true)
    }

    /// A git action asked about in the folder that was on show is never
    /// done in the one on show now (#297): every such question is closed,
    /// and that is said.
    private func closeGitQuestions() {
        let open = discarding != nil || pendingCommitAction != nil || droppingStash != nil || deletingBranch != nil || confirmingAbort || pendingRewrite != nil
        discarding = nil
        discardingIn = nil
        pendingCommitAction = nil
        droppingStash = nil
        deletingBranch = nil
        confirmingAbort = false
        pendingRewrite = nil
        rewriteAskedAgain?.cancel()
        rewriteAskedAgain = nil
        if open { notice = GitQuestionWords.closedForAnotherFolder }
    }

    // MARK: Handoff

    /// Agents a conversation of `agent` can be handed to.
    /// The agents a conversation can be handed to. In its own folder that is
    /// every other agent; in another folder the same agent can take it too.
    func handoffTargets(from agent: String, sameFolder: Bool = true) -> [AgentInfo] {
        sameFolder ? installedAgents.filter { $0.id != agent } : installedAgents
    }

    func agentID(of session: SessionInfo) -> String? {
        session.agent
    }

    /// How many tabs the strip shows.
    var tabCount: Int { visibleTabs.count }

    /// Shows the tab in the given place of the strip, counted from 1.
    func selectTab(number: Int) {
        let tabs = visibleTabs
        if tabs.indices.contains(number - 1) { selectStripTab(tabs[number - 1]) }
    }

    /// Shows the tab `offset` places after the one in front, wrapping.
    func selectTab(offset: Int) {
        let tabs = visibleTabs
        guard !tabs.isEmpty else { return }
        let current = frontStripTab.flatMap { tabs.firstIndex(of: $0) } ?? (offset > 0 ? -1 : 0)
        selectStripTab(tabs[(current + offset + tabs.count) % tabs.count])
    }

    /// Closes the tabs of files and the diff, leaving the terminals. A file
    /// given as `kept` stays open too; `keepDiff` leaves the diff tab.
    /// Pinned tabs are closed one at a time only, never with the rest.
    func closeFileTabs(except kept: String? = nil, keepDiff: Bool = false, pane: String? = nil) {
        // Of one pane, those in it only (#69).
        let inPane = pane.flatMap { paneLayout.pane($0) }.map { Set($0.tabs) }
        if !keepDiff {
            for diff in diffTabs {
                let group = TabID.holder(.diffs, project(ofPath: diff.folder))
                if !tabLayout.isPinned(group), inPane?.contains(group) ?? true { closeDiffTab(diff.tabID) }
            }
        }
        let elsewhere = inPane.map { tabs in Set(files.documents.map(\.path).filter { !tabs.contains(TabID.holder(.files, project(ofPath: $0))) }) } ?? []
        files.closeAll(except: kept, keeping: pinnedFilePaths.union(elsewhere))
    }

    /// Whether a request closes a tab of the strip: one it does not keep,
    /// not pinned, in its pane.
    private func closes(_ group: String, by request: CloseRequest) -> Bool {
        let inPane = request.pane.flatMap { paneLayout.pane($0) }.map { Set($0.tabs) }
        return group != request.keepGroup && !tabLayout.isPinned(group) && (inPane?.contains(group) ?? true)
    }

    /// The sessions a request would end: what the tabs it closes hold, an
    /// agent with its shells.
    func sessionsEnded(by request: CloseRequest) -> [SessionInfo] {
        sessions.filter { closes(stripTab(of: TabID.session($0)), by: request) }
    }

    /// Closes every tab but the one the request keeps. Ending a session at
    /// work is asked about first; shells at their prompt and done agents
    /// end with the tabs.
    func closeTabs(_ request: CloseRequest = CloseRequest()) {
        if asksToClose(request) { pendingCloseRequest = request } else { closeTabsConfirmed(request) }
    }

    /// Whether a request is asked about first: a session it ends is at work.
    func asksToClose(_ request: CloseRequest) -> Bool {
        sessionsEnded(by: request).contains(where: \.isBusy)
    }

    func closeTabsConfirmed(_ request: CloseRequest) {
        for diff in diffTabs where closes(TabID.holder(.diffs, project(ofPath: diff.folder)), by: request) { closeDiffTab(diff.tabID) }
        let keptFiles = files.documents.map(\.path).filter { !closes(TabID.holder(.files, project(ofPath: $0)), by: request) }
        files.closeAll(except: nil, keeping: Set(keptFiles))
        for session in sessionsEnded(by: request) { close(session.id) }
        // What was kept comes to the front, not past a file with unsaved
        // changes that is asking what to do.
        if let kept = request.keepGroup, files.pendingClose == nil { selectStripTab(kept) }
    }

    /// Closes the tab in front: a file is closed, a session is ended.
    func closeFrontTab() {
        if let id = browserInFront, let tab = browsers.tab(forTab: id) {
            closeBrowserTab(tab)
        } else if diffInFront {
            closeDiffTab()
        } else if let path = files.active {
            files.requestClose(path)
        } else if let id = selectedSession {
            requestEnd(id)
        }
    }

    /// Opens the handoff sheet for a conversation.
    func requestHandoff(_ conversation: Conversation) {
        guard !handoffTargets(from: conversation.agent).isEmpty else {
            notice = HandoffWords.noOtherAgent
            return
        }
        pendingHandoff = conversation
    }

    /// Opens the handoff sheet for what a running session is working on. The
    /// session's conversation is the newest one its agent has in that folder.
    func requestHandoff(session: SessionInfo) {
        guard let agent = agentID(of: session) else { return }
        if isRemote {
            // The conversations are on the other Mac: its host lists them.
            pendingSessionHandoff = session
            connection?.send(.history(path: session.cwd))
            return
        }
        let name = session.title
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let conversations = AgentHistory.conversations(in: session.cwd).filter { $0.agent == agent }
            // The host already worked out which conversation the session is
            // having; without that, the newest one since it started.
            let newest =
                conversations.first { $0.sessionID == session.conversationID }
                ?? conversations.first { $0.updatedAt >= session.createdAt.addingTimeInterval(-5) }
            DispatchQueue.main.async {
                guard let self else { return }
                if let newest {
                    self.requestHandoff(newest)
                } else {
                    self.notice = HandoffWords.noConversation(name)
                }
            }
        }
    }

    /// Passes a conversation on to another agent: writes the handoff file,
    /// then starts `target` in a new session with a prompt to read it.
    /// `note` is what the user wants the receiving agent to know.
    /// `plan` and `prompt` are what the handoff sheet showed, the prompt
    /// possibly edited there.
    /// `folder` is where the receiving agent starts: the conversation's own
    /// folder, or another one to carry the work over to.
    func handoff(_ conversation: Conversation, to target: AgentInfo, plan: Handoff.Plan, prompt: String, note: String, in folder: String? = nil) {
        guard canStartSessions() else { return }
        Telemetry.shared.record(
            .handoff(from: .init(id: conversation.agent), to: .init(id: target.id), otherFolder: folder != nil && folder != conversation.cwd))
        let size = startingSize
        beginStarting("Handing off to \(target.name)…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Handoff.prepare(conversation, to: target.id, plan: plan, prompt: prompt, note: note, in: folder) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let prepared):
                    self.selectNextAttached = true
                    self.connection?.send(.create(CreateRequest(command: prepared.command, cwd: prepared.directory, title: target.name, size: size)))
                    // The new session lives in the folder it was handed to:
                    // that folder is shown, and added to the list if it is
                    // new, so its changes and files are what the side panel has.
                    if self.folders.contains(where: { $0.path == prepared.directory }) {
                        self.selectedFolder = prepared.directory
                    } else {
                        self.pendingFolderSelection = prepared.directory
                        self.connection?.send(.addFolder(path: prepared.directory))
                    }
                case .failure(let error):
                    self.starting = nil
                    self.notice = "\(error)"
                }
            }
        }
    }

    /// On another Mac the handoff file is written there, by its host:
    /// this asks what the receiving agent would be told, and `handoff`
    /// then names that plan.
    struct RemoteHandoffPlan: Equatable {
        let id: String
        let prompt: String
    }
    @Published private(set) var remoteHandoffPlan: RemoteHandoffPlan?
    private var pendingSessionHandoff: SessionInfo?

    func requestRemoteHandoffPlan(for conversation: Conversation) {
        remoteHandoffPlan = nil
        connection?.send(.handoffPlan(agent: conversation.agent))
    }

    func handoffOnRemote(_ conversation: Conversation, to target: AgentInfo, plan: String, prompt: String?, note: String, in folder: String?) {
        guard canStartSessions() else { return }
        Telemetry.shared.record(
            .handoff(from: .init(id: conversation.agent), to: .init(id: target.id), otherFolder: folder != nil && folder != conversation.cwd))
        selectNextAttached = true
        beginStarting("Handing off to \(target.name)…")
        connection?.send(
            .handoff(
                agent: conversation.agent, sessionID: conversation.sessionID, cwd: conversation.cwd, target: target.id, plan: plan, prompt: prompt,
                note: note, size: startingSize, folder: folder))
        if let folder, folders.contains(where: { $0.path == folder }) { selectedFolder = folder }
    }

    /// Continues a conversation in a new worktree of the folder on show
    /// (#150): the host makes it, writes the handoff file there and starts
    /// `target` in it; what fails is said as any handoff's.
    func handoffInNewWorktree(_ conversation: Conversation, to target: AgentInfo, branch: String?, from: String?) {
        guard canStartSessions(), let folder = panelFolder else { return }
        Telemetry.shared.record(.handoff(from: .init(id: conversation.agent), to: .init(id: target.id), otherFolder: true))
        selectNextAttached = true
        beginStarting("Handing off to \(target.name)…")
        connection?.send(
            .handoff(
                agent: conversation.agent, sessionID: conversation.sessionID, cwd: conversation.cwd, target: target.id, plan: nil, prompt: nil,
                note: "", size: startingSize, folder: folder, worktree: NewWorktree(branch: branch, from: from)))
    }

    // MARK: Folders of another Mac

    /// A folder of the other Mac, while one is being picked to add: an
    /// open panel shows this Mac's disk, which is the wrong one.
    @Published private(set) var browseListing: DirectoryListing?
    @Published var showBrowseFolders = false

    func browse(_ path: String?) {
        connection?.send(.listDirectory(path: path))
    }

    /// The repositories directly inside a folder of the other Mac, as the
    /// handoff offers to continue in, by folder. This Mac's are looked for
    /// on its own disk.
    @Published private(set) var repositories: [String: [String]] = [:]
    private var repositoriesAsked: Set<String> = []

    func askRepositories(in folder: String) {
        guard isRemote else { return }
        repositoriesAsked.insert(folder)
        connection?.send(.files(path: folder))
    }

    func addRemoteFolder(_ path: String) {
        connection?.send(.addFolder(path: path))
        pendingFolderSelection = path
        showBrowseFolders = false
    }

    // MARK: History

    /// Every conversation, or with `ofFolder` the folder on show's.
    func refreshHistory(ofFolder: Bool = false) {
        let directory = panelFolder
        if ofFolder && directory == nil {
            folderHistory = []
            return
        }
        if isRemote {
            connection?.send(.history(path: ofFolder ? directory : nil))
            return
        }
        // Each list has its own count: one asked for does not drop the other.
        if ofFolder { folderHistoryGeneration += 1 } else { historyGeneration += 1 }
        let generation = ofFolder ? folderHistoryGeneration : historyGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = ofFolder ? AgentHistory.conversations(in: directory ?? "") : AgentHistory.allConversations()
            DispatchQueue.main.async {
                guard let self, generation == (ofFolder ? self.folderHistoryGeneration : self.historyGeneration) else { return }
                if ofFolder {
                    if self.panelFolder == directory, self.folderHistory != found { self.folderHistory = found }
                } else if self.history != found {
                    self.history = found
                }
            }
        }
    }

    /// Reopens a past conversation in its agent, in a new session.
    func resume(_ conversation: Conversation) {
        guard canStartSessions() else { return }
        lastError = nil
        selectNextAttached = true
        let size = startingSize
        let name = agents.first { $0.id == conversation.agent }?.name
        beginStarting("Resuming the conversation in \(name ?? conversation.agent)…")
        connection?.send(.create(CreateRequest(command: conversation.resumeCommand, cwd: conversation.cwd, title: name, size: size)))
    }

    func refreshDiff() {
        guard let directory = panelFolder else {
            diff = nil
            return
        }
        if isRemote {
            // Answered with `diff`, which is applied where it arrives. Not
            // while a commit is waiting for its own answer, which is the same.
            if pendingCommit != directory { sendForDiff(.diff(path: directory), in: directory) }
            return
        }
        diffGeneration += 1
        let generation = diffGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = GitDiff.snapshot(directory: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.diffGeneration, self.panelFolder == directory else { return }
                self.apply(snapshot, to: directory)
            }
        }
    }

    /// Shows a folder's changes as they are now, and has the diff's tab follow.
    private func apply(_ snapshot: DiffSnapshot, to directory: String) {
        // What the worktrees' chips say of this one is then stale (#43):
        // how many files are changed, its branch, what it is ahead by.
        if let diff, let selectedFolder, diff.files.count != snapshot.files.count || diff.branch != snapshot.branch || diff.ahead != snapshot.ahead {
            listWorktrees(selectedFolder)
        }
        if diff != snapshot { diff = snapshot }
        follow(snapshot, in: directory)
    }

    /// Has each diff follow the change it shows, in the folder or in one of
    /// its submodules, theirs too (#44).
    private func follow(_ snapshot: DiffSnapshot, in directory: String) {
        for tab in diffTabs where tab.commit == nil {
            if tab.folder == directory {
                follow(tab, in: snapshot, directory: directory)
            } else if tab.folder.hasPrefix(directory + "/"), tab.inSubmodule,
                !snapshot.submodules.contains(where: { tab.folder == $0.directory(in: directory) || tab.folder.hasPrefix($0.directory(in: directory) + "/") })
            {
                // Nothing is changed in its submodule any more. A diff of
                // another worktree of the folder is not this: it stays.
                closeDiffTab(tab.tabID)
            }
        }
        for inside in snapshot.submodules {
            let place = inside.directory(in: directory)
            if diffTabs.contains(where: { $0.commit == nil && ($0.folder == place || $0.folder.hasPrefix(place + "/")) }) {
                follow(inside.changes, in: place)
            }
        }
    }

    /// A diff shows its change as it is now. A file that was just staged
    /// or unstaged is followed into its new list.
    private func follow(_ tab: OpenDiff, in snapshot: DiffSnapshot, directory: String) {
        guard var now = snapshot.files.first(where: { $0.id == tab.file.id }) ?? snapshot.files.first(where: { $0.path == tab.file.path }) else {
            // A change that is gone, committed for one, takes its diff with it.
            closeDiffTab(tab.tabID)
            return
        }
        if isRemote {
            // The list comes without the diffs. The one on show is kept
            // until the file's own, asked for here, replaces it.
            if now.isStaged == tab.file.isStaged { now.patch = tab.file.patch }
            connection?.send(.diffFile(path: directory, file: now.path, staged: now.isStaged))
        }
        if now != tab.file { updateDiff(tab.tabID, to: OpenDiff(folder: directory, file: now, inSubmodule: tab.inSubmodule)) }
    }

    /// The change that has a tab in the middle pane, if any.
    var diffTabFile: FileDiff? { diffTab?.file }

    /// The change to mark in the Git tab's list: the diff tab's, while the
    /// list is of its folder.
    var diffTabFileInList: FileDiff? { diffTab?.folder == panelFolder && diffTab?.commit == nil ? diffTab?.file : nil }

    /// The commit the diff tab's change belongs to, when it is a commit's
    /// or a stash's.
    var diffTabCommit: CommitInfo? { diffTab?.commit }
    /// What the diff tab says its change is of: a commit's hash, "STASH",
    /// or nil for a change that is not committed.
    var diffTabLabel: String? { diffTab?.label ?? diffTab?.commit?.short }

    /// Shows a change's diff in the middle pane. There is one diff tab; it
    /// follows the change picked in the Git tab.
    /// - Parameter submodule: The submodule the file is changed in (#44),
    ///   nil for a change of the folder itself.
    func openDiff(_ file: FileDiff, in submodule: String? = nil) {
        guard let folder = directory(of: submodule) else { return }
        putDiff(OpenDiff(folder: folder, file: file, inSubmodule: submodule != nil))
        // From another Mac the list has no diffs in it: this file's is asked for.
        if isRemote {
            loadingDiffFile = true
            connection?.send(.diffFile(path: folder, file: file.path, staged: file.isStaged))
        }
        showDiffTab()
    }

    func showDiffTab() {
        guard let tab = diffTab else { return }
        files.active = nil
        browserInFront = nil
        if diffInFront { frontChanged() }
        diffInFront = true
        // Its folder comes with it, as a session's does: the Git tab lists
        // that folder's changes, staging acts on it, and the diff is read again.
        if selectedFolder != tab.folder, folders.contains(where: { $0.path == tab.folder }) { selectedFolder = tab.folder }
    }

    /// Opens a diff, or brings up the one it has, with its change now.
    private func putDiff(_ open: OpenDiff) {
        if let index = diffTabs.firstIndex(where: { $0.tabID == open.tabID }) { diffTabs[index] = open } else { diffTabs.append(open) }
        diffShownID = open.tabID
    }

    /// A diff's change, as it is now, in its place.
    private func updateDiff(_ id: String, to open: OpenDiff) {
        guard let index = diffTabs.firstIndex(where: { $0.tabID == id }), diffTabs[index] != open else { return }
        diffTabs[index] = open
    }

    /// Shows one of the diffs.
    func showDiff(_ id: String) {
        guard diffTabs.contains(where: { $0.tabID == id }) else { return }
        if diffShownID != id {
            diffShownID = id
            if diffInFront { frontChanged() }
        }
        showDiffTab()
    }

    /// Closes a diff, the one shown unless said: the one beside it in its
    /// project is shown in its place, if any.
    func closeDiffTab(_ id: String? = nil) {
        guard let id = id ?? diffTab?.tabID, let index = diffTabs.firstIndex(where: { $0.tabID == id }) else { return }
        let closing = diffTabs.remove(at: index)
        guard diffShownID == id else { return }
        let project = project(ofPath: closing.folder)
        let beside = diffTabs.filter { self.project(ofPath: $0.folder) == project }
        diffShownID = beside.last?.tabID
        if beside.isEmpty {
            diffInFront = false
        } else if diffInFront {
            frontChanged()
        }
    }

    /// Stages files for the next commit. No files means every change.
    func stage(_ files: [FileDiff], in submodule: String? = nil) {
        let paths = files.map(\.path)
        if isRemote, let directory = directory(of: submodule) {
            sendForDiff(.gitStage(path: directory, files: paths), in: directory)
            return
        }
        git(in: submodule) { GitActions.stage(paths, in: $0) }
    }

    // MARK: Submodules (#44)

    /// The folder git is run in: the one the side panel shows, or a
    /// submodule inside it.
    func directory(of submodule: String?) -> String? {
        guard let folder = panelFolder else { return nil }
        return submodule.map { (folder as NSString).appendingPathComponent($0) } ?? folder
    }

    /// Whether a change of a list is the one the diff's tab shows.
    func isInDiffTab(_ file: FileDiff, in submodule: String?) -> Bool {
        guard let tab = diffTab, tab.commit == nil else { return false }
        return tab.folder == directory(of: submodule) && tab.file.id == file.id
    }

    /// Stages the change the diff's tab shows, or unstages it, in the
    /// folder the tab is of: a submodule's own, for a file in one.
    func toggleStageOfDiffTab() {
        guard let tab = diffTab, tab.commit == nil else { return }
        let paths = [tab.file.path]
        let staged = tab.file.isStaged
        if isRemote {
            sendForDiff(staged ? .gitUnstage(path: tab.folder, files: paths) : .gitStage(path: tab.folder, files: paths), in: tab.folder)
            return
        }
        git(at: tab.folder) { staged ? GitActions.unstage(paths, in: $0) : GitActions.stage(paths, in: $0) }
    }

    /// The submodule the diff's tab is in, as the folder on show names it.
    var diffTabSubmodule: String? {
        guard let tab = diffTab, tab.inSubmodule, let folder = panelFolder, tab.folder.hasPrefix(folder + "/") else { return nil }
        return String(tab.folder.dropFirst(folder.count + 1))
    }

    /// Commits what is staged inside a submodule, with the message of its
    /// own box (#151), kept as the folder's are, by its directory. Its new
    /// commit is then a change of the folder, to be committed there.
    func commitSubmodule(_ path: String) {
        guard let directory = directory(of: path), !isCommitting else { return }
        let message = commitMessages[directory] ?? ""
        isCommitting = true
        if isRemote {
            // As the folder's own commit: the message is kept until the
            // other Mac's answer says git took it, not thrown away before
            // (#302).
            if sendForDiff(.gitCommit(path: directory, message: message), in: directory) {
                pendingCommit = directory
            } else {
                isCommitting = false
                notice = NotConnectedWords.notCommitted(macName)
            }
            return
        }
        git(in: path, { GitActions.commit(message: message, in: $0) }) { [weak self] succeeded in
            self?.isCommitting = false
            if succeeded { self?.commitMessages[directory] = nil }
        }
    }

    /// Takes files out of the next commit. No files means all of them.
    func unstage(_ files: [FileDiff], in submodule: String? = nil) {
        let paths = files.map(\.path)
        if isRemote, let directory = directory(of: submodule) {
            sendForDiff(.gitUnstage(path: directory, files: paths), in: directory)
            return
        }
        git(in: submodule) { GitActions.unstage(paths, in: $0) }
    }

    // MARK: Commits (#36)

    /// The commits of the folder the side panel shows, newest first, as
    /// far as they were asked for, and whether there are older ones.
    @Published private(set) var commits: [CommitInfo] = []
    @Published private(set) var commitsMore = false
    @Published private(set) var loadingCommits = false
    /// The branch whose commits are listed; nil for the checked out one.
    @Published var commitsBranch: String? { didSet { if commitsBranch != oldValue { loadCommits() } } }
    /// What each commit that was opened changed, by its hash.
    @Published private(set) var commitDetails: [String: CommitDetails] = [:]
    /// The commit that is opened out in the list, with its message and files.
    @Published var openedCommit: String?
    /// A revert or a cherry-pick that waits to be confirmed.
    @Published var pendingCommitAction: PendingCommitAction?

    struct PendingCommitAction: Identifiable {
        let action: CommitActionQuestion.Action
        let commit: CommitInfo
        var id: String { action.rawValue + commit.hash }
    }

    /// How many commits are asked for at a time.
    nonisolated static let commitsPage = 50
    /// Tells an answer for the list as it is from one for a list since replaced.
    private var commitsGeneration = 0

    /// Reads the first page of commits again.
    func loadCommits() {
        commitsGeneration += 1
        commits = []
        commitsMore = false
        loadCommits(skip: 0)
    }

    /// Reads the next page, when there is one and none is on its way.
    func loadMoreCommits() {
        guard commitsMore, !loadingCommits else { return }
        loadCommits(skip: commits.count)
    }

    private func loadCommits(skip: Int) {
        guard let directory = panelFolder else { return }
        loadingCommits = true
        let branch = commitsBranch
        if isRemote {
            connection?.send(.gitLog(path: directory, branch: branch, skip: skip, limit: Self.commitsPage))
            return
        }
        let generation = commitsGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = GitActions.log(in: directory, branch: branch, skip: skip, limit: Self.commitsPage)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.commitsGeneration, self.panelFolder == directory else { return }
                self.took(found.commits, skip: skip, more: found.more)
            }
        }
    }

    private func took(_ list: [CommitInfo], skip: Int, more: Bool) {
        loadingCommits = false
        switch CommitPages.add(list, skip: skip, to: commits) {
        case .listed(let all):
            commits = all
            commitsMore = more
        case .stale:
            // The same commit twice would be two rows of one id (#300).
            loadCommits()
        case .other:
            break
        }
    }

    /// Opens a commit out in the list, or closes it, and reads what it changed.
    func toggle(_ commit: CommitInfo) {
        if openedCommit == commit.hash {
            openedCommit = nil
            return
        }
        openedCommit = commit.hash
        guard commitDetails[commit.hash] == nil, let directory = panelFolder else { return }
        if isRemote {
            connection?.send(.gitShow(path: directory, hash: commit.hash))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let details = GitActions.show(commit.hash, in: directory)
            DispatchQueue.main.async { self?.commitDetails[commit.hash] = details ?? CommitDetails(commit: commit) }
        }
    }

    /// Shows what a commit did to one file, in the diff's tab.
    func openDiff(_ file: FileDiff, of commit: CommitInfo) {
        guard let folder = panelFolder else { return }
        putDiff(OpenDiff(folder: folder, file: file, commit: commit))
        loadingDiffFile = false
        showDiffTab()
    }

    func copyHash(of commit: CommitInfo) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commit.hash, forType: .string)
    }

    func commitActionConfirmed(_ pending: PendingCommitAction) {
        guard let directory = panelFolder else { return }
        let hash = pending.commit.hash
        let revert = pending.action == .revert
        sync(revert ? "revert" : "cherry-pick", in: directory, revert ? .gitRevert(path: directory, hash: hash) : .gitCherryPick(path: directory, hash: hash)) {
            revert ? GitActions.revert(hash, in: $0) : GitActions.cherryPick(hash, in: $0)
        }
    }

    // MARK: Stash (#38)

    /// What is in the stash of the folder the side panel shows, newest first.
    @Published private(set) var stashes: [StashInfo] = []
    /// The files each stash that was opened holds, by its hash.
    @Published private(set) var stashFiles: [String: [FileDiff]] = [:]
    /// The stash that is opened out in the list.
    @Published var openedStash: String?
    /// The stash the user is asked about before it is dropped.
    @Published var droppingStash: StashInfo?

    func loadStashes() {
        guard let directory = panelFolder else {
            stashes = []
            return
        }
        if isRemote {
            connection?.send(.gitStashes(path: directory))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = GitActions.stashes(in: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panelFolder == directory else { return }
                self.stashes = list
            }
        }
    }

    /// Runs a change to the stash here or on the other Mac, then shows the
    /// stash and the changes as they are.
    private func changeStash(_ message: (String) -> ClientMessage, _ action: @escaping (String) -> String?) {
        guard let directory = panelFolder else { return }
        if isRemote {
            sendForDiff(message(directory), in: directory)
            return
        }
        git(action) { [weak self] _ in self?.loadStashes() }
    }

    /// Puts the folder's changes aside, the new files too when asked.
    func stash(named name: String, untracked: Bool) {
        changeStash({ .gitStash(path: $0, message: name, untracked: untracked) }) { GitActions.stash(message: name, untracked: untracked, in: $0) }
    }

    /// Opens a stash out in the list, or closes it, and reads what it holds.
    func toggle(_ stash: StashInfo) {
        if openedStash == stash.hash {
            openedStash = nil
            return
        }
        openedStash = stash.hash
        guard stashFiles[stash.hash] == nil, let directory = panelFolder else { return }
        if isRemote {
            connection?.send(.gitStashShow(path: directory, hash: stash.hash))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let files = GitActions.stashFiles(stash.hash, in: directory)
            DispatchQueue.main.async { self?.stashFiles[stash.hash] = files ?? [] }
        }
    }

    func applyStash(_ stash: StashInfo, pop: Bool) {
        changeStash({ .gitStashApply(path: $0, hash: stash.hash, pop: pop) }) { GitActions.applyStash(stash.hash, pop: pop, in: $0) }
    }

    func dropStashConfirmed() {
        guard let stash = droppingStash else { return }
        droppingStash = nil
        if openedStash == stash.hash { openedStash = nil }
        changeStash({ .gitStashDrop(path: $0, hash: stash.hash) }) { GitActions.dropStash(stash.hash, in: $0) }
    }

    /// Shows what a stash holds of one file, in the diff's tab.
    func openDiff(_ file: FileDiff, of stash: StashInfo) {
        guard let folder = panelFolder else { return }
        putDiff(OpenDiff(folder: folder, file: file, commit: CommitInfo(hash: stash.hash, subject: stash.message, date: stash.date), label: "STASH"))
        loadingDiffFile = false
        showDiffTab()
    }

    // MARK: Branches (#35)

    /// The branches of the folder the side panel shows, its own first.
    /// Read when the list of them is opened, and after each change to them.
    @Published private(set) var branches: [BranchInfo] = []
    /// The branch the user is asked about before it is deleted, and whether
    /// this is the second question, for one with commits of its own.
    @Published var deletingBranch: (branch: BranchInfo, again: Bool)?

    func loadBranches() {
        guard let directory = panelFolder else {
            branches = []
            return
        }
        if isRemote {
            connection?.send(.gitBranches(path: directory))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = GitActions.branches(in: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panelFolder == directory else { return }
                self.branches = list
            }
        }
    }

    /// Runs a change to the branches here or on the other Mac, then shows
    /// the branches and the changes as they are.
    private func changeBranches(_ message: (String) -> ClientMessage, _ action: @escaping (String) -> String?) {
        guard let directory = panelFolder else { return }
        if isRemote {
            sendForDiff(message(directory), in: directory)
            return
        }
        git(action) { [weak self] _ in self?.loadBranches() }
    }

    func switchBranch(_ branch: BranchInfo) {
        changeBranches({ .gitSwitch(path: $0, branch: branch.name) }) { GitActions.switchTo(branch.name, in: $0) }
    }

    func createBranch(named name: String, from start: String?, checkout: Bool) {
        changeBranches({ .gitCreateBranch(path: $0, name: name, from: start, checkout: checkout) }) {
            GitActions.createBranch(name, from: start, checkout: checkout, in: $0)
        }
    }

    func renameBranch(_ branch: BranchInfo, to name: String) {
        changeBranches({ .gitRenameBranch(path: $0, from: branch.name, to: name) }) { GitActions.renameBranch(branch.name, to: name, in: $0) }
    }

    /// Asked first; a branch with commits of its own is asked about twice.
    func requestDeleteBranch(_ branch: BranchInfo) { deletingBranch = (branch, false) }

    func deleteBranchConfirmed() {
        guard let asked = deletingBranch else { return }
        if !asked.branch.isMerged && !asked.again {
            deletingBranch = (asked.branch, true)
            return
        }
        deletingBranch = nil
        let force = !asked.branch.isMerged
        changeBranches({ .gitDeleteBranch(path: $0, name: asked.branch.name, force: force) }) {
            GitActions.deleteBranch(asked.branch.name, force: force, in: $0)
        }
    }

    /// The changes the user is asked about before they are discarded (#39).
    @Published var discarding: [FileDiff]?
    /// The submodule they are changed in, nil for the folder's own.
    private var discardingIn: String?

    /// What is not staged in the folder, or in a submodule of it.
    private func unstaged(in submodule: String?) -> [FileDiff] {
        guard let submodule else { return diff?.unstaged ?? [] }
        return diff?.submodules.first { $0.path == submodule }?.changes.unstaged ?? []
    }

    /// Asks before discarding changes that are not staged. No files means
    /// every one of them.
    func requestDiscard(_ files: [FileDiff], in submodule: String? = nil) {
        let asked = files.isEmpty ? unstaged(in: submodule) : files.filter { !$0.isStaged }
        guard !asked.isEmpty else { return }
        discardingIn = submodule
        discarding = asked
    }

    /// Discards what was asked about: back to what is staged or committed,
    /// and to the Trash what git does not track.
    func discardConfirmed() {
        guard let asked = discarding else { return }
        discarding = nil
        // By name, also when it is every change: only what the user was
        // asked about, not one made since, nor a file past those listed (#50).
        let submodule = discardingIn
        let paths = asked.map(\.path)
        if isRemote, let directory = directory(of: submodule) {
            sendForDiff(.gitDiscard(path: directory, files: paths), in: directory)
            return
        }
        git(in: submodule) { GitActions.discard(paths, in: $0) }
    }

    /// Commits what is staged in the selected folder with the message written for it.
    func commit() {
        guard let directory = panelFolder, !isCommitting else { return }
        let message = commitMessages[directory] ?? ""
        isCommitting = true
        // The last commit is being amended: this replaces it (#41).
        let amends = amending[directory] != nil
        if isRemote {
            // Answered with the changes as they are then, after an error if git refused.
            if sendForDiff(amends ? .gitAmend(path: directory, message: message) : .gitCommit(path: directory, message: message), in: directory) {
                pendingCommit = directory
            } else {
                isCommitting = false
                notice = NotConnectedWords.notCommitted(macName)
            }
            return
        }
        git({ amends ? GitActions.amend(message: message, in: $0) : GitActions.commit(message: message, in: $0) }) { [weak self] succeeded in
            self?.isCommitting = false
            if succeeded {
                self?.commitMessages[directory] = nil
                self?.amending[directory] = nil
            }
        }
    }

    // MARK: Conflicts (#42)

    /// Aborting what is stopped on conflicts waits to be confirmed.
    @Published var confirmingAbort = false

    /// Resolves a file that conflicts by taking one side, or as it is now.
    func resolve(_ file: FileDiff, as resolution: GitActions.Resolution) {
        if isRemote, let directory = panelFolder {
            sendForDiff(.gitResolve(path: directory, file: file.path, take: resolution.rawValue), in: directory)
            return
        }
        git { GitActions.resolve(file.path, as: resolution, in: $0) }
    }

    /// Opens a file that conflicts in the editor, markers and all.
    func edit(conflict file: FileDiff) {
        guard let directory = panelFolder else { return }
        files.open((directory as NSString).appendingPathComponent(file.path))
    }

    /// Goes on with the merge, rebase, cherry-pick or revert that stopped.
    func continueOperation() {
        guard let directory = panelFolder else { return }
        sync("continue", in: directory, .gitContinue(path: directory)) { GitActions.continueOperation(in: $0) }
    }

    func abortOperationConfirmed() {
        guard let directory = panelFolder else { return }
        sync("abort", in: directory, .gitAbort(path: directory)) { GitActions.abortOperation(in: $0) }
    }

    // MARK: Parts of a file (#40)

    /// Stages, unstages or discards one hunk of a file's change, or the
    /// lines of it that were picked. The file's diff is read again after.
    func apply(_ use: PatchParts.Use, hunk: PatchHunk, picked: Set<Int>?, of file: FileDiff) {
        guard let patch = PatchParts.patch(path: file.path, hunk: hunk, picked: picked, use: use) else { return }
        // In the folder the diff's tab is of: a submodule's own, for a file in one (#44).
        guard let directory = diffTab?.folder ?? panelFolder else { return }
        if isRemote {
            sendForDiff(.gitApplyPart(path: directory, file: file.path, patch: patch, use: use.rawValue), in: directory)
            return
        }
        git(at: directory) { GitActions.applyPart(patch, use: use, file: file.path, in: $0) }
    }

    // MARK: Amend and undo the last commit (#41)

    /// The commit being amended, by folder: the commit box then replaces
    /// it, with the message it had to begin with.
    @Published private(set) var amending: [String: LastCommit] = [:]
    /// Undoing or amending that waits to be confirmed.
    @Published var pendingRewrite: PendingRewrite?
    /// The second question about undoing a pushed commit, on its way.
    private var rewriteAskedAgain: DispatchWorkItem?

    struct PendingRewrite: Identifiable {
        let action: RewriteCommitQuestion.Action
        let last: LastCommit
        var again = false
        var id: String { action.rawValue + last.commit.hash + (again ? "again" : "") }
    }

    /// Whether the folder the side panel shows has its last commit being amended.
    var isAmending: Bool { panelFolder.map { amending[$0] != nil } ?? false }

    /// Reads the last commit, here or on the other Mac, and goes on with it.
    private func withLastCommit(_ then: @escaping (LastCommit) -> Void) {
        guard let directory = panelFolder else { return }
        if isRemote {
            // The answer, for this folder only (#297).
            lastCommitWanted = { [weak self] last in
                guard self?.panelFolder == directory else { return }
                then(last)
            }
            connection?.send(.gitLastCommit(path: directory))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let last = GitActions.lastCommit(in: directory)
            DispatchQueue.main.async {
                guard let self, self.panelFolder == directory else { return }
                if let last { then(last) } else { self.notice = LastCommit.noneYet }
            }
        }
    }

    /// What is done with another Mac's last commit once it has said it.
    private var lastCommitWanted: ((LastCommit) -> Void)?

    /// Starts amending the last commit: its message is put in the commit
    /// box, and what is staged goes into it when the box commits. One a
    /// remote has already is asked about first.
    func requestAmend() {
        withLastCommit { [weak self] last in
            if last.isPushed { self?.pendingRewrite = PendingRewrite(action: .amend, last: last) } else { self?.beginAmend(last) }
        }
    }

    private func beginAmend(_ last: LastCommit) {
        guard let directory = panelFolder else { return }
        amending[directory] = last
        commitMessages[directory] = last.message
        // The commit box is among the changes: that is where to go on.
        UserDefaults.standard.set("changes", forKey: "gitPane")
    }

    /// Leaves the last commit as it is; the message goes with it.
    func cancelAmend() {
        guard let directory = panelFolder, amending[directory] != nil else { return }
        amending[directory] = nil
        commitMessages[directory] = nil
    }

    /// Asks before the last commit is undone.
    func requestUndoCommit() {
        withLastCommit { [weak self] last in self?.pendingRewrite = PendingRewrite(action: .undo, last: last) }
    }

    func rewriteConfirmed(_ pending: PendingRewrite) {
        switch pending.action {
        case .amend:
            beginAmend(pending.last)
        case .undo:
            // One a remote has is asked about once more.
            if pending.last.isPushed && !pending.again {
                // After the dialog has gone: one that is presented while
                // another closes is not shown.
                let again = DispatchWorkItem { [weak self] in
                    self?.pendingRewrite = PendingRewrite(action: .undo, last: pending.last, again: true)
                }
                // Not asked again in another folder (#297).
                rewriteAskedAgain = again
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: again)
                return
            }
            guard let directory = panelFolder else { return }
            sync("undo", in: directory, .gitUndoCommit(path: directory)) { GitActions.undoLastCommit(in: $0) }
        }
    }

    /// True from picking a change on another Mac until its diff is here.
    @Published private(set) var loadingDiffFile = false
    /// The folder a commit on another Mac is waiting to hear about.
    private var pendingCommit: String?
    /// How many answers with a folder's changes another Mac still owes.
    private var diffAnswersDue: [String: Int] = [:]

    /// Sends another Mac's host something it answers with the folder's
    /// changes. False when there is no connection to send it on.
    @discardableResult
    private func sendForDiff(_ message: ClientMessage, in directory: String) -> Bool {
        guard let connection else { return false }
        diffAnswersDue[directory, default: 0] += 1
        connection.send(message)
        return true
    }

    /// Runs a git change in the selected folder off the main thread, then
    /// shows what git said if it failed and reads the changes again.
    private func git(in submodule: String? = nil, _ action: @escaping (String) -> String?, then: ((Bool) -> Void)? = nil) {
        guard let directory = directory(of: submodule) else { return }
        git(at: directory, action, then: then)
    }

    private func git(at directory: String, _ action: @escaping (String) -> String?, then: ((Bool) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let problem = action(directory)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let problem { self.notice = problem }
                then?(problem == nil)
                self.refreshDiff()
                self.files.refresh()
            }
        }
    }

    // MARK: Pairing

    /// Asks the host for a fresh pairing code. Earlier codes stop working.
    func requestPairingCode() {
        justPaired = nil
        pairingCode = nil
        connection?.send(.createPairingCode)
    }

    /// Asks the host what each way is like now.
    func checkRemoteWays() {
        connection?.send(.checkRemoteWays)
    }

    func setRemoteWay(_ way: RemoteWay, on: Bool) {
        connection?.send(.setRemoteWay(way, on: on))
    }

    /// Called when the pairing sheet closes: a code nobody is looking at
    /// should not keep working.
    func cancelPairingCode() {
        pairingCode = nil
        justPaired = nil
        connection?.send(.cancelPairingCode)
    }

    /// Takes a device's access away. It has to be paired again to come back.
    func revoke(_ device: DeviceInfo) {
        connection?.send(.revokeDevice(id: device.id))
    }

    var hostPort: UInt16 { port }
}

/// What is in front (#178): the session, the page, the diff, the item each
/// group shows. Kept by `AppModel`, told by this object, which only what
/// shows them observes.
@MainActor
final class FrontState: ObservableObject {}
