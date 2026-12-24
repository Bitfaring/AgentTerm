import AgentTermKit
import AppKit
import Observation

/// A dialog over the window.
enum Popup: Equatable {
    case pair
    case addComputer(link: String)
    case folders
    case options
    case plugins
    case offer
}

/// The window of the Mac app: what the core and the user say goes to the desk, which decides, and what
/// that asks of AppKit is done here.
@MainActor
@Observable
final class WindowModel {
    private(set) var state = CoreState()
    private(set) var shown = Shown()
    var settings: Settings {
        get { shown.settings }
        set {
            guard newValue != settings, let change = try? JSONEncoder().encode(newValue) else { return }
            let cursor = settings.cursor
            desk("changeSettings", String(decoding: change, as: UTF8.self))
            if settings.cursor != cursor { act("setCursor", String(settings.cursor.style)) }
        }
    }
    private(set) var popup: Popup?
    private(set) var pairing: Pairing?
    /// What is written in the views, by view and then by field.
    private(set) var written = Written()
    /// Whether the window is the one in use.
    var isActive = false { didSet { if isActive != oldValue { desk("isActive", String(isActive)) } } }
    /// Of the session in each half.
    var gridSizes: [Side: (cols: Int, rows: Int)] = [:]
    var gridSize: (cols: Int, rows: Int)? { gridSizes[shown.side] }
    /// What is written in the settings' field, which is saved when they are closed.
    var startup: String?

    @ObservationIgnored private(set) var core: Core?
    /// One for each half, which say so themselves.
    @ObservationIgnored private let terminals = NSHashTable<TerminalView>.weakObjects()
    @ObservationIgnored weak var window: NSWindow?
    /// Makes another window, for a folder that this one is not in.
    @ObservationIgnored var openWindow: (@MainActor (Beginning) -> Void)?
    @ObservationIgnored private let desk: Desk

    /// The core keeps what it has to in `folder`.
    init?(folder: URL) {
        guard let desk = Desk(file: folder.appendingPathComponent("window.json")) else { return nil }
        self.desk = desk
        look()
    }

    func add(_ terminal: TerminalView) { terminals.add(terminal) }

    /// That of the half in use.
    var terminal: TerminalView? { terminals.allObjects.first { $0.side == shown.side } }

    /// Has the desk do something, and shows what came of it.
    private func desk(_ name: String, _ value: String? = nil) {
        let next = desk.act(name, value, on: core)
        look()
        switch next {
        case .chooseFolder: chooseFolder()
        case .openWindow:
            if let folder = value, let computer = state.current { openWindow?(Beginning(computer: computer, folder: folder)) }
        case nil: break
        }
    }

    private func look() {
        do {
            let now = try desk.shown()
            if now != shown { shown = now }
        } catch {
            // A mistake of ours: what the core shows and what is read here are not the same.
            NSLog("AgentTerm: the window's state could not be read: \(error)")
        }
    }

    func start(folder: URL, in beginning: Beginning? = nil) -> Bool {
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let kept = folder.appendingPathComponent("app", isDirectory: true)
        core = Core(folder: kept, device: name, kind: .init(rawValue: 0), hasHost: true) { [weak self] state, screen in
            if state { self?.changed() }
            if screen { self?.terminals.allObjects.forEach { $0.read() } }
        }
        guard let core else { return false }
        core.act("setCursor", String(settings.cursor.style))
        // The window was laid out before there was anybody to tell its size.
        terminals.allObjects.forEach { $0.fit() }
        if let beginning { desk.begin(in: beginning) }
        core.act("connect", beginning?.computer ?? Computer.here)
        changed()
        return true
    }

    /// The window is closed for good.
    func leave() { act("disconnect") }

    // The core

    private func changed() {
        guard let core else { return }
        let (before, used, open) = (state, shown.side, shown.half?.onScreen.open)
        let news = desk.follow(core)
        look()
        do {
            state = try desk.state()
        } catch {
            NSLog("AgentTerm: the core's state could not be read: \(error)")
            return
        }
        let link = core.pairing
        if link != pairing { pairing = link }
        if news.contains(.elsewhere), case .addComputer = popup { popup = nil }
        if news.contains(.offered) { popup = .offer }
        if state.contents != before.contents { written.follow(state.contents) }
        let isNews = state.notices.contains { !before.notices.contains($0) }
        if settings.notifies, !isActive, isNews { NSApp.requestUserAttention(.informationalRequest) }
        if state.notices != before.notices {
            let waiting = state.notices.count(where: \.isQuestion)
            NSApp.dockTile.badgeLabel = waiting > 0 ? String(waiting) : nil
        }
        for terminal in terminals.allObjects {
            terminal.follow(shown.half(terminal.side)?.onScreen ?? OnScreen())
            terminal.read()
        }
        // The half in use may have gone with its last session.
        let now = shown.half?.onScreen.open
        if shown.side != used || now != nil && now != open { focusTerminal() }
        window?.title = shown.title
    }

    /// In the half in use, or in the one that is said.
    func start(_ program: Program, in side: Side? = nil) {
        if let side { turn(to: side) }
        switch program {
        case .terminal: desk("start")
        case .shell(let name): desk("startShell", name)
        case .launcher(let launcher): desk("start", launcher.id)
        }
    }

    /// Split like that already, it is one again.
    func split(by axis: Shown.Axis) {
        desk("splitBy", axis.rawValue)
        focusTerminal()
    }

    /// The user goes on in that half.
    func turn(to side: Side) {
        guard side != shown.side, shown.half(side) != nil else { return }
        desk("turnTo", side.rawValue)
        focusTerminal()
    }

    func setShare(_ share: Double) { desk("setShare", String(share)) }

    func open(_ session: SessionID) {
        desk("open", String(session))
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
        if let center = shown.center { hide(center) } else if let shown = shown.half?.onScreen.shown { askEnd(shown) }
    }

    /// The one after the one on screen, or before it for -1.
    func openTab(by step: Int) {
        desk("openTabAfter", String(step))
        focusTerminal()
    }

    func openTab(at place: Int) {
        desk("openTabAt", String(place))
        focusTerminal()
    }

    func act(_ name: String, _ value: String? = nil) { core?.act(name, value) }

    func say(_ message: String) { core?.act("say", message) }

    // Folders

    func chooseFolder() {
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
        panel.directoryURL = shown.firstFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard let self else { return }
            if answer == .OK, let url = panel.url { open(folder: url.path) } else { desk("chooseNone") }
        }
    }

    func open(folder chosen: String) {
        popup = nil
        act("endListing")
        desk("openFolder", chosen)
        remember()
    }

    func forget(folder: String) { desk("forgetFolder", folder) }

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
            desk("chooseNone")
            act("endListing")
        case .addComputer: act("cancelPair")
        case .options:
            saveStartup()
            remember()
        case .plugins, nil: break
        }
        if popup == nil { focusTerminal() }
    }

    /// What was written in the settings' field, when it is another than before.
    private func saveStartup() {
        if let startup, let saved = state.settings?.startup, startup != saved {
            core?.act("changeSettings", json: SettingsChange(startup: startup))
        }
        startup = nil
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

    func askRestart() {
        ask(Words.restartQuestion, Words.restartWarning, yes: Words.restart) { [weak self] in
            Task { [weak self] in
                // It takes its time. The windows connect again by themselves.
                let problem = await Task.detached { Core.restartHost() }.value
                if let problem { self?.say(problem) }
            }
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

    func write(_ text: String, in field: String, of view: String) { written.write(text, in: field, of: view) }

    func act(in view: String, _ action: String, isOn: Bool? = nil) {
        core?.act("inView", json: InView(view: view, action: action, isOn: isOn, inputs: written.all(of: view)))
    }

    func act(in view: String, _ button: Part.Button) {
        guard let question = button.ask else { return act(in: view, button.action) }
        ask(question, "", yes: button.title) { [weak self] in self?.act(in: view, button.action) }
    }

    func answer(_ notice: Notice, _ action: String) {
        core?.act("answer", json: ["notice": notice.id, "action": action])
    }

    func hide(_ notice: Notice) { desk("hideNotice", notice.id) }

    func show(_ id: String) { desk("showView", id) }

    func hide(_ id: String) {
        desk("hideView", id)
        focusTerminal()
    }

    func move(_ id: String, to area: Area) {
        guard let move = try? JSONEncoder().encode(["view": id, "area": area.rawValue]) else { return }
        desk("moveView", String(decoding: move, as: UTF8.self))
    }

    func showSessions() { desk("showSessions") }

    // The window

    func useUsualFontSize() { desk("usualFontSize") }

    func focusTerminal() {
        guard shown.isTerminalSeen, popup == nil, let terminal else { return }
        window?.makeFirstResponder(terminal)
    }

    func remember() {
        if let window, !window.styleMask.contains(.fullScreen) {
            let frame = window.frame
            settings.place = [frame.minX, frame.minY, frame.maxX, frame.maxY].map { Int($0.rounded()) }
        }
        if let why = desk.save() { NSLog("AgentTerm: the window's settings could not be saved: \(why)") }
    }
}
