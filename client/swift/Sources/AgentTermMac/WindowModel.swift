import AgentTermKit
import AppKit
import Observation

/// Started as soon as it can be.
enum Wanted: Equatable {
    /// What a plugin starts, or a shell.
    case new(Launcher?)
    /// The session that is in the folder already, or a shell.
    case inFolder
}

/// A dialog over the window.
enum Popup: Equatable {
    case pair
    case addComputer(link: String)
    case folders
    case options
    case plugins
    case offer
}

/// What the window does with what the core says and the user asks for: the same as the Windows app,
/// in client/windows/src/window.rs.
@MainActor
@Observable
final class WindowModel {
    private(set) var state = CoreState()
    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            if settings.cursor != oldValue.cursor { core?.act("setCursor", String(settings.cursor.style)) }
            tellViews()
        }
    }
    private(set) var popup: Popup?
    private(set) var pairing: Pairing?
    /// Where all that is started here starts. None until one is chosen, or a session is shown.
    private(set) var folder: String?
    /// The views opened in the place of the terminal, and the one that is there now.
    private(set) var opened: [String] = []
    private(set) var center: String?
    /// The notices the user has put away here.
    private(set) var hidden: Set<String> = []
    /// What is written in the views, by view and then by field.
    private(set) var written: [String: [String: Written]] = [:]
    /// Whether the window is the one in use.
    var isActive = false { didSet { tellWhatIsSeen() } }
    /// Of the session on screen.
    var gridSize: (cols: Int, rows: Int)?

    @ObservationIgnored private(set) var core: Core?
    @ObservationIgnored weak var terminal: TerminalView?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private let settingsFile: URL
    /// What waits for a folder, or for the computer to answer.
    @ObservationIgnored private(set) var wanted: Wanted?
    /// The session that was on screen, and where among the tabs.
    @ObservationIgnored private var last: (session: SessionID, place: Int)?

    struct Written: Equatable {
        var text: String
        var revision: Int
    }

    /// The core keeps what it has to in `folder`.
    init(folder: URL) {
        settingsFile = folder.appendingPathComponent("window.json")
        settings = Settings.load(from: settingsFile)
    }

    func start(folder: URL) -> Bool {
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let kept = folder.appendingPathComponent("app", isDirectory: true)
        core = Core(folder: kept, device: name, kind: .init(rawValue: 0), hasHost: true) { [weak self] state, screen in
            if state { self?.changed() }
            if screen { self?.terminal?.read() }
        }
        guard let core else { return false }
        core.act("setCursor", String(settings.cursor.style))
        // The window was laid out before there was anybody to tell its size.
        terminal?.fit()
        core.act("connect", Computer.here)
        changed()
        return true
    }

    // The core

    private func changed() {
        guard let core else { return }
        let before = state
        do {
            state = try core.state()
        } catch {
            // A mistake of ours: what the core shows and what is read here are not the same.
            NSLog("AgentTerm: the core's state could not be read: \(error)")
            return
        }
        let now = core.pairing
        if now != pairing { pairing = now }
        if state.current != before.current {
            (folder, wanted, last) = (nil, nil, nil)
            if case .addComputer = popup { popup = nil }
        }
        follow()
        followViews(before)
        let isNews = state.notices.contains { !before.notices.contains($0) }
        if settings.bounces, !isActive, isNews { NSApp.requestUserAttention(.informationalRequest) }
        if state.notices != before.notices {
            let waiting = state.notices.count(where: \.isQuestion)
            NSApp.dockTile.badgeLabel = waiting > 0 ? String(waiting) : nil
        }
        if state.open != before.open || state.opening != before.opening {
            terminal?.sessionChanged(to: state.open)
            if state.open != nil, before.open != state.open { focusTerminal() }
        }
        window?.title = state.session(state.open).map { "\($0.title) – \(Words.app)" } ?? Words.app
        terminal?.read()
    }

    /// Opens what should be on screen after a change.
    private func follow() {
        if state.isConnected, folder != nil, wanted != nil {
            startWanted()
        } else if state.shown == nil, let last, state.session(last.session) == nil {
            self.last = nil
            let next = state.sessions.indices.contains(last.place) ? state.sessions[last.place] : state.sessions.last
            if let next { core?.open(next.id) }
        }
        if let open = state.open, let place = state.sessions.firstIndex(where: { $0.id == open }) {
            last = (open, place)
        }
    }

    private func startWanted() {
        guard let folder, let wanted else { return }
        self.wanted = nil
        switch wanted {
        case .new(let launcher): core?.create(command: launcher?.command, title: launcher?.title, folder: folder)
        case .inFolder:
            if let session = state.sessions.last(where: { Folders.isSame($0.cwd, folder) }) {
                open(session.id)
            } else {
                core?.create(command: nil, title: nil, folder: folder)
            }
        }
    }

    /// Now when there is a folder and the computer answers, and once there is otherwise.
    private func start(_ wanted: Wanted) {
        self.wanted = wanted
        if folder == nil { chooseFolder() } else if state.isConnected { startWanted() }
    }

    func start(_ launcher: Launcher?) {
        center = nil
        tellViews()
        start(.new(launcher))
    }

    func open(_ session: SessionID) {
        if center != nil {
            center = nil
            tellViews()
        }
        if state.shown != session { core?.open(session) }
        if folder == nil { folder = state.session(session)?.cwd }
        focusTerminal()
    }

    /// A shell is closed as any tab is; an agent may be at work.
    func askEnd(_ id: SessionID) {
        guard let session = state.session(id) else { return }
        guard session.look?.isCareful == true else { return end(id) }
        ask(Words.endQuestion(session.title), Words.endWarning, yes: Words.end) { [weak self] in self?.end(id) }
    }

    private func end(_ session: SessionID) { core?.end(session) }

    func closeTab() {
        if let center { hide(center) } else if let shown = state.shown { askEnd(shown) }
    }

    /// The one after the one on screen, or before it for -1.
    func openTab(by step: Int) {
        let count = state.sessions.count
        guard count > 0 else { return }
        let now = state.sessions.firstIndex { $0.id == state.shown } ?? 0
        open(state.sessions[(now + step + count) % count].id)
    }

    func openTab(at place: Int) {
        if state.sessions.indices.contains(place) { open(state.sessions[place].id) }
    }

    func act(_ name: String, _ value: String? = nil) { core?.act(name, value) }

    func say(_ message: String) { core?.act("say", message) }

    // Folders

    var recent: [String] { settings.recent[state.current ?? ""] ?? [] }

    func chooseFolder() {
        let first = folder ?? recent.first
        guard state.current == Computer.here else {
            popup = .folders
            act("endListing")
            return act("listFolders")
        }
        guard let window else { return }
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.canCreateDirectories = true
        panel.message = Words.folderWhy
        panel.directoryURL = first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard let self else { return }
            if answer == .OK, let url = panel.url { open(folder: url.path) } else { wanted = nil }
        }
    }

    func open(folder chosen: String) {
        popup = nil
        act("endListing")
        let chosen = Folders.written(chosen)
        let computer = state.current ?? ""
        var isFolder: ObjCBool = false
        let isThere = FileManager.default.fileExists(atPath: chosen, isDirectory: &isFolder) && isFolder.boolValue
        if computer == Computer.here, !isThere {
            settings.forget(folder: chosen, on: computer)
            wanted = nil
            return say(Words.noFolder(chosen))
        }
        settings.opened(folder: chosen, on: computer)
        folder = chosen
        remember()
        center = nil
        tellViews()
        start(wanted ?? .inFolder)
    }

    func forget(folder: String) { settings.forget(folder: folder, on: state.current ?? "") }

    // Computers and devices

    func connect(_ computer: String) {
        if state.current != computer { act("connect", computer) }
    }

    func askForget(_ computer: Computer) {
        ask(Words.forgetQuestion(computer.name), Words.forgetWarning(computer.name), yes: Words.forget) { [weak self] in
            guard let self else { return }
            let wasCurrent = state.current == computer.id
            act("forget", computer.id)
            if wasCurrent { act("connect", Computer.here) }
        }
    }

    /// With a link that was opened, or else the one that was copied. The user still says to pair.
    func addComputer(link: String? = nil) {
        let copied = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLink = { (text: String) in text.hasPrefix("agentterm") && text.contains("://pair?") }
        popup = .addComputer(link: [link, copied].compactMap(\.self).first(where: isLink) ?? "")
    }

    func pairDevice() {
        popup = .pair
        act("startPairing")
    }

    // Dialogs

    func show(_ wanted: Popup) {
        popup = wanted
        if wanted == .plugins { act("visitMarket") }
    }

    func closePopup() {
        let closed = popup
        popup = nil
        switch closed {
        case .offer:
            act("takeOffer", "false")
            show(.plugins)
        case .pair: act("endPairing")
        case .folders:
            wanted = nil
            act("endListing")
        case .addComputer: act("cancelPair")
        case .options: remember()
        case .plugins, nil: break
        }
        if popup == nil { focusTerminal() }
    }

    func takeOffer() {
        act("takeOffer", "true")
        show(.plugins)
    }

    func choosePluginFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "wasm") ?? .data]
        guard let window = window?.attachedSheet ?? window else { return }
        panel.beginSheetModal(for: window) { [weak self] answer in
            if answer == .OK, let url = panel.url { self?.act("lookAtPluginFile", url.path) }
        }
    }

    func askRemove(_ plugin: Plugin) {
        ask(Words.removePlugin(plugin.name), Words.removePluginWarning, yes: Words.remove) { [weak self] in
            self?.act("removePlugin", plugin.id)
            self?.act("visitMarket")
        }
    }

    func ask(_ title: String, _ text: String, yes: String, then act: @escaping @MainActor () -> Void) {
        guard let window = window?.attachedSheet ?? window else { return }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, text)
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: Words.cancel)
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { act() } }
    }

    /// `link` is of the web: the core finds no other.
    func browse(_ link: String) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()),
            NSWorkspace.shared.open(url)
        else { return say(Words.noBrowser(link)) }
    }

    // Views

    /// Puts right what the window remembers of views, once there are others.
    private func followViews(_ before: CoreState) {
        if state.offered != nil, state.offered != before.offered { popup = .offer }
        if state.isConnected {
            let there = settings.views(in: .center, of: state).map(\.id)
            opened.removeAll { !there.contains($0) }
        }
        if let center, !opened.contains(center) { self.center = nil }
        if state.revealed != before.revealed, let revealed = state.revealed { show(revealed.view) }
        if state.contents != before.contents { takeInputs() }
        if state.views != before.views || state.current != before.current { tellViews() }
    }

    /// What is written is the user's, whatever else in the view changes. A new number replaces it.
    private func takeInputs() {
        for (view, parts) in state.contents {
            for case .input(let input) in parts where written[view]?[input.id]?.revision != input.revision {
                written[view, default: [:]][input.id] = Written(text: input.value, revision: input.revision)
            }
        }
    }

    func write(_ text: String, in field: String, of view: String) { written[view]?[field]?.text = text }

    func act(in view: String, _ action: String, isOn: Bool? = nil) {
        struct InView: Encodable {
            let view: String
            let action: String
            let isOn: Bool?
            let inputs: [String: String]
        }
        let inputs = (written[view] ?? [:]).mapValues(\.text)
        core?.act("inView", json: InView(view: view, action: action, isOn: isOn, inputs: inputs))
    }

    func act(in view: String, _ button: Part.Button) {
        guard let question = button.ask else { return act(in: view, button.action) }
        ask(question, "", yes: button.title) { [weak self] in self?.act(in: view, button.action) }
    }

    func answer(_ notice: Notice, _ action: String) {
        core?.act("answer", json: ["notice": notice.id, "action": action])
    }

    func hide(_ notice: Notice) {
        hidden = hidden.filter { id in state.notices.contains { $0.id == id } }
        hidden.insert(notice.id)
    }

    /// What waits for the user in sessions that are not on screen.
    var cards: [Notice] {
        let seen = isActive && center == nil ? state.open : nil
        return state.notices.filter { notice in
            let isElsewhere = notice.session == nil || notice.session != seen
            let isToldByItsTab = !notice.isQuestion && notice.session != nil
            return isElsewhere && !isToldByItsTab && !hidden.contains(notice.id)
        }
    }

    func show(_ id: String) {
        guard let view = state.views.first(where: { $0.id == id }) else { return }
        let area = settings.area(of: view)
        if area == .center {
            if !opened.contains(id) { opened.append(id) }
            center = id
        } else {
            settings.shown[area.rawValue] = id
            if area == .left { settings.isListOpen = true }
            if area == .right { settings.isPanelOpen = true }
        }
        tellViews()
    }

    func hide(_ id: String) {
        // They remember what they showed, for when they are opened again.
        if settings.view(in: .left, of: state)?.id == id { settings.isListOpen = false }
        if settings.view(in: .right, of: state)?.id == id { settings.isPanelOpen = false }
        for area in [Area.top, .bottom] where settings.shown[area.rawValue] == id {
            settings.shown[area.rawValue] = nil
        }
        opened.removeAll { $0 == id }
        if center == id { center = nil }
        tellViews()
        if center == nil { focusTerminal() }
    }

    func move(_ id: String, to area: Area) {
        // The panel stays for the others that are in it.
        let isPanelOpen = settings.isPanelOpen
        hide(id)
        settings.isPanelOpen = isPanelOpen
        settings.places[id] = area
        show(id)
    }

    func showSessions() {
        let hasView = settings.view(in: .left, of: state) != nil
        settings.shown[Area.left.rawValue] = nil
        settings.isListOpen = hasView || !settings.isListOpen
    }

    /// Has the core show what the window has room for.
    private func tellViews() {
        let areas: [Area] = [.top, .right, .bottom, .left]
        let seen = areas.compactMap { settings.view(in: $0, of: state)?.id } + [center].compactMap(\.self)
        core?.act("showViews", json: seen)
        tellWhatIsSeen()
    }

    // The window

    /// The session on screen is seen only when no view is in its place.
    private func tellWhatIsSeen() { act("inFront", String(isActive && center == nil)) }

    var isTerminalSeen: Bool { center == nil && state.shown != nil }

    func focusTerminal() {
        guard isTerminalSeen, popup == nil, let terminal else { return }
        window?.makeFirstResponder(terminal)
    }

    func remember() {
        if let window, !window.styleMask.contains(.fullScreen) { settings.frame = NSStringFromRect(window.frame) }
        do {
            try settings.save(to: settingsFile)
        } catch {
            NSLog("AgentTerm: the window's settings could not be saved: \(error)")
        }
    }
}
