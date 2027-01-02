import AgentTermClient
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import AppKit
import SwiftUI

/// What the host says: `handle` says whose it is, and what takes more than a
/// few lines has a function of its own.
extension AppModel {
    func handle(_ message: ServerMessage) {
        switch message {
        case .welcome(let version, _, let release, let revision):
            welcomed(by: version, release: release, revision: revision)
            if isRemote { connection?.send(.routes) }
        case .routes(let routes):
            reached(by: routes)
        case .sessions(let list):
            listed(list)
        case .agents(let list):
            agents = list
            agentsLoaded = true
        case .startAtLogin(let on):
            startAtLogin = on
        case .noticeSeen:
            // Seen on another device: its notice is handled, which the host
            // says on its own (`noticeHandled`).
            break
        case .macInUse(let inUse):
            hostSaysMacInUse = inUse
        // A phone's: the Mac app has the files and the browser itself.
        case .pictureSaved, .fileRead, .web, .tunnelTook, .tunnelClosed: break
        case .pushState:
            // For the iPhone (#66): a Mac is not told through Apple.
            break
        case .notice(let notice):
            notices.show(notice)
        case .noticeAlert(let id, let notice):
            alerted(id, notice)
        case .noticeHandled(let id, _):
            noticeHandled(id)
        case .shellSettings(let settings, let login, let shells):
            shellSettings = settings
            loginShell = login
            availableShells = shells
        case .keepAwake(let on):
            keepAwake = on
        case .keepAwakeOptions(let options):
            keepAwakeOptions = options
        case .agentSetup(let report):
            agentSetupSaid(report)
        case .tabLayout(let layout):
            arranged(as: layout)
        case .folders(let list):
            folders = list.map(Folder.init)
            if selectedFolder == nil || !list.contains(selectedFolder ?? "") { selectedFolder = list.first }
            migrateLocalFolders(known: list)
        case .attached(let info, let request):
            attached(to: info, request: request)
        case .replayed(let id):
            replaying.remove(id)
            controllers[id]?.endReplay()
        case .resized(let id, let size, let driver, let by):
            resized(id, to: size, driver: driver, by: by)
        case .exited(let id, _):
            exited(id)
        case .error(let text, let request):
            refused(text, request: request)
        case .pairingCode(let code, let expiresAt):
            pairingCode = PairingCode(code: code, expiresAt: expiresAt)
        case .remoteWays(let ways):
            remoteWays = ways
        case .devices(let list):
            listedDevices(list)
        case .accountUsage(let list):
            accountUsage = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { $1 })
        case .directory(let listing):
            browseListing = listing
        case .failures(let list):
            failures = list
        case .paired, .replaying:
            break
        }
    }

    /// The host let this window in, and said which it is.
    private func welcomed(by version: Int, release: String?, revision: String?) {
        hostVersion = version
        tellWhetherInFront()
        refreshAgentSetup()
        hostMatch = ProtocolMatch(host: version)
        otherBuildOfHost = hostMatch == .same ? Self.otherBuild(release: release, revision: revision) : nil
        if hostMatch != .same { Telemetry.shared.record(.versionMismatch(hostIsOlder: hostMatch == .hostOlder)) }
        // Said of the host that was there before, an older one: over
        // once a host of this release answers (#214, principle 3).
        if hostMatch == .same, notice == HostErrorWords.olderHost { notice = nil }
        wasConnected = true
        host.answered()
    }

    /// The host said its sessions as they are now.
    private func listed(_ list: [SessionInfo]) {
        sessionsKnown = true
        let before = sessions.first { $0.id == selectedSession }?.state
        sessions = list
        if NSApp.isActive, place == .sessions {
            let isDriving = selectedSession.flatMap { controllers[$0] }?.isDriver == true
            reader.stateChanged(from: before, to: list.first { $0.id == selectedSession }?.state, isDriving: isDriving)
        }
        notices.change { $0.keep { shown in list.contains { $0.id == shown.session && $0.state == shown.state } } }
        // Pick up sessions that were already running before this window opened.
        let first = selectedSession ?? leftInFront(among: list)
        for info in list where controllers[info.id] == nil {
            // Its last lines only, until it is looked at (PERF-15). The
            // one that is put on show has all of them at once.
            if info.id == first { attachedInFull.insert(info.id) }
            connection?.send(.attach(session: info.id, size: info.size, history: info.id == first ? nil : TerminalController.linesOutOfSight))
        }
        openPendingHandoff()
    }

    /// The session to show first as the window opens: in the project of the
    /// first one, the tab the keyboard was in when the app was quit.
    private func leftInFront(among list: [SessionInfo]) -> SessionID? {
        guard let first = list.first else { return nil }
        // Its folder may not be one of the list: then it is among the others.
        let split = splits[first.cwd] ?? splits[""]
        let tab = split?.focusedTab(members: list.map(TabID.session))
        guard let left = list.first(where: { TabID.session($0) == tab }), left.cwd == first.cwd || splits[first.cwd] == nil else { return first.id }
        return left.id
    }

    /// The host said how the tabs are arranged.
    private func arranged(as layout: TabLayout) {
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
        if first { showFirstSession() }
        // Outside the guard: what this window adds or drops is sent on.
        syncTabs()
    }

    /// A session's output comes here from now on, one just started too.
    private func attached(to info: SessionInfo, request: Int?) {
        if controllers[info.id] == nil { controllers[info.id] = makeController(for: info.id) }
        // What follows is the session's earlier output, until `replayed`.
        controllers[info.id]?.beginReplay(size: info.size)
        replaying.insert(info.id)
        if !sessions.contains(where: { $0.id == info.id }) { sessions.append(info) }
        // The shell launched for a part of the split, known by its
        // request, before it is put in front below (#189).
        if let request { partLaunched(request: request, session: info) }
        if selectNextAttached || selectedSession == nil {
            // Started from the header or a menu: the session is looked at
            // in Sessions, wherever the window was.
            if selectNextAttached { show(.sessions, toggling: false) }
            selectNextAttached = false
            selectedSession = info.id
        }
    }

    /// A session has another size: this window's when it is the driver.
    private func resized(_ id: SessionID, to size: TermSize, driver: Bool, by: SizeDriver?) {
        if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].size = size }
        guard let controller = controllers[id] else { return }
        controller.hostResized(to: size, driver: driver)
        foreignSizes[id] = controller.foreignSize
        sizeDrivers[id] = driver ? nil : by
    }

    /// A session is over.
    private func exited(_ id: SessionID) {
        controllers[id] = nil
        foreignSizes[id] = nil
        sizeDrivers[id] = nil
        sessions.removeAll { $0.id == id }
        if selectedSession == id {
            // What its pane shows next, the tab before it, comes to the
            // front: not a session of another pane or project (#69).
            syncTabs()
            adoptFocusedFront()
        }
    }

    /// The host could not do what it was asked.
    private func refused(_ text: String, request: Int?) {
        // A launch refused brings nothing in front: the next session
        // someone else starts (a device)
        // is not taken for it, and takes neither the front nor the
        // keyboard (#299).
        selectNextAttached = false
        // The part waiting for the launch this refuses waits no more, and
        // what failed is said below; the other parts still wait (#189).
        if let request { stopPartWait(request: request) }
        if isRemote, text == "invalid token", let mac = remote {
            // The other Mac took this one off its paired devices.
            forget(mac)
            notice = "\(mac.name) removed this Mac from its paired devices. Pair with it again to use it from here."
            return
        }
        lastError = text
        // A host of an earlier release that could not read something:
        // the banner already says it is one, with Restart Host, and
        // stays for as long as that is so (#214). Not said twice.
        if text == "malformed message", hostMatch == .hostOlder { return }
        // Always said, where the user is looking (#66): never only kept.
        notice = HostErrorWords.words(for: text)
    }

    private func listedDevices(_ list: [DeviceInfo]) {
        // A device that appears while a code is on show used that code.
        if pairingCode != nil, let new = list.first(where: { device in !devices.contains { $0.id == device.id } }) {
            justPaired = new
            pairingCode = nil
        }
        devices = list
    }

    /// Puts the session that was asked for in full on show before its lines
    /// come, so that the window is built once, with its terminal in it. Not
    /// before the folders and the tabs are known: they say which project it
    /// is in.
    private func showFirstSession() {
        guard selectedSession == nil, !folders.isEmpty, let info = sessions.first(where: { attachedInFull.contains($0.id) }) else { return }
        if controllers[info.id] == nil { controllers[info.id] = makeController(for: info.id) }
        selectedSession = info.id
    }
}
