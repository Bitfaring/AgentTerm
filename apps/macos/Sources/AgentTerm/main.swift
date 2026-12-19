import AppKit

/// A window holding one terminal. Tabs are the system's window tabs.
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    static let tabbingIdentifier = "AgentTerm.terminal"
    let terminal: TerminalView
    var onClose: ((TerminalWindowController) -> Void)?
    private var closeObserver: NSObjectProtocol?
    /// The session shown, when it is held by a service (this Mac's or another computer's).
    let session: UInt64?
    let connection: RemoteConnection?
    /// Closed by the user (⌘W, the close button), not because the shell ended or the app quits.
    private var isClosedByUser = false

    isolated deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    init(cwd: String? = nil, remote: (connection: RemoteConnection, session: UInt64)? = nil) {
        terminal = TerminalView(cwd: cwd, remote: remote)
        session = remote?.session
        connection = remote?.connection
        let size = terminal.contentSize(cols: 80, rows: 24)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.title = "AgentTerm"
        window.tabbingIdentifier = TerminalWindowController.tabbingIdentifier
        window.tabbingMode = .automatic
        window.contentView = terminal
        window.contentResizeIncrements = terminal.cellSizeInPoints
        window.contentMinSize = terminal.contentSize(cols: 20, rows: 5)
        window.appearance = Settings.shared.nsAppearance
        window.isReleasedWhenClosed = false
        // A covered window draws nothing, and an app started from a script is not brought to the
        // front: measured windows float so their frames are real.
        if Perf.isEnabled { window.level = .floating }
        super.init(window: window)
        window.delegate = self
        window.initialFirstResponder = terminal
        window.addTitlebarAccessoryViewController(
            RemoteTitlebarButtons(
                computerName: remote.flatMap {
                    $0.connection.isLocal ? nil : ($0.connection.computer?.name ?? $0.connection.hostName)
                }))
        // Another computer's tab says whose it is.
        let computer =
            remote.flatMap {
                $0.connection.isLocal ? nil : " — \($0.connection.computer?.name ?? $0.connection.hostName)"
            } ?? ""
        terminal.onTitleChange = { [weak window] title in
            window?.title = (title.isEmpty ? "AgentTerm" : title) + computer
        }
        // A session the service already had keeps its title until the next change.
        let knownTitle = remote.flatMap { remote in
            remote.connection.tabs.first { $0.session == remote.session }?.title
        }
        if let knownTitle, !knownTitle.isEmpty {
            window.title = knownTitle + computer
        } else if !computer.isEmpty {
            window.title = "AgentTerm" + computer
        }
        terminal.onExit = { [weak window] in window?.close() }
        // A forgotten computer's tabs close with it.
        if let connection = remote?.connection {
            closeObserver = NotificationCenter.default.addObserver(
                forName: RemoteConnection.didClose, object: connection, queue: .main
            ) { [weak window] _ in MainActor.assumeIsolated { window?.close() } }
        }
        terminal.onCellSizeChange = { [weak window, weak terminal] in
            guard let window, let terminal else { return }
            window.contentResizeIncrements = terminal.cellSizeInPoints
            window.contentMinSize = terminal.contentSize(cols: 20, rows: 5)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        isClosedByUser = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        terminal.close()
        // Closing one of this Mac's tabs ends its shell (owner, 2026-12-19). Quitting does not:
        // the service keeps the shells for the next launch. Another computer's tab only closes
        // here.
        if isClosedByUser, let connection, connection.isLocal, let session { connection.closeTab(session) }
        onClose?(self)
    }

    /// The tab bar's "+" button.
    override func newWindowForTab(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.newTab(sender)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [TerminalWindowController] = []
    private var settingsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Perf.mark("did-finish-launching")
        NSApp.mainMenu = makeMainMenu()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
        // Measurements are of the terminal alone: its tabs run in the app.
        if !Perf.isEnabled { LocalService.shared.start() }
        if let local = LocalService.shared.connection {
            local.onTabsListed = { [weak self] in self?.localTabsListed() }
            // A service that never answers leaves a terminal in the app, not an empty screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.serviceWait) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.hasListedLocalTabs, self.controllers.isEmpty else { return }
                    NSLog("AgentTerm: the service did not answer; this tab runs in the app")
                    self.openWindow(tabbedWith: nil)
                }
            }
        } else {
            openWindow(tabbedWith: nil)
            Perf.mark("window-ordered-front")
        }
        ComputersPopover.shared.openTab = { [weak self] connection, session in
            self?.openRemoteTab(connection, session)
        }
        ComputersPopover.shared.localWindows = { [weak self] in
            (self?.controllers ?? []).filter { $0.connection?.isLocal ?? true }.compactMap(\.window)
        }
        ComputersPopover.shared.newLocalTab = { [weak self] in
            guard let self else { return }
            // Beside this Mac's tabs, not in the window of another computer's tab.
            let local = self.controllers.first { $0.connection?.isLocal ?? true }?.window
            local?.makeKeyAndOrderFront(nil)
            self.newTab(nil)
        }
        PairWindowController.shared.onPaired = { [weak self] computer in
            // A computer just paired: its first tab opens, so the pairing shows it worked.
            guard let self, let connection = PairedComputers.shared.connection(to: computer) else { return }
            if let first = connection.tabs.first {
                self.openRemoteTab(connection, first.session)
                return
            }
            // The tab list can come just after the sign-in: the first tab opens when it does.
            connection.onTabsListed = { [weak self, weak connection] in
                guard let self, let connection, let first = connection.tabs.first else { return }
                connection.onTabsListed = nil
                self.openRemoteTab(connection, first.session)
            }
        }
        NSApp.activate()
        if Perf.isEnabled {
            Perf.shared.onCommand = { [weak self] command in self?.perform(command) }
            Perf.shared.start()
        }
    }

    /// A command from the measurement script (see `Perf`).
    private func perform(_ command: String) {
        // The newest window, not the key one: the owner may click another app while it runs.
        let newest = controllers.last
        switch command {
        case "window": newWindow(nil)
        case "tab": openWindow(tabbedWith: newest?.window)
        case "close": newest?.window?.performClose(nil)
        case "key":
            if let terminal = newest?.terminal { Perf.shared.injectKey(into: terminal) }
        case let size where size.hasPrefix("size "):
            // `size <columns> <rows>`: the newest window's grid.
            let numbers = size.split(separator: " ").dropFirst().compactMap { Int($0) }
            if numbers.count == 2, let newest, let window = newest.window {
                window.setContentSize(newest.terminal.contentSize(cols: numbers[0], rows: numbers[1]))
            }
        case "quit": NSApp.terminate(nil)
        default: Perf.report("error unknown command \(command)")
        }
        Perf.report("ok \(command)")
    }

    /// A pairing link opened anywhere on this Mac (Messages, Notes, a browser) pairs with the
    /// computer it names.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "agentterm" {
            PairWindowController.shared.pair(link: url.absoluteString)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { newTab(nil) }
        return true
    }

    // MARK: - This Mac's tabs, held by the service

    private static let serviceWait: TimeInterval = 5
    private var hasListedLocalTabs = false
    /// Sessions closed here that the service may still list for a moment.
    private var closingSessions: Set<UInt64> = []
    /// Every tab is being ended to quit: an empty list must not open a fresh tab.
    private var isEndingEveryTab = false

    /// The service's tabs arrived or changed. At launch, each gets its window again, or a first
    /// tab opens; later, a tab opened from a device shows here too, and a window whose session
    /// is gone closes.
    private func localTabsListed() {
        guard !isEndingEveryTab, let local = LocalService.shared.connection else { return }
        let sessions = local.tabs.map(\.session)
        closingSessions.formIntersection(sessions)
        if !hasListedLocalTabs {
            hasListedLocalTabs = true
            Perf.mark("tabs-listed")
            if sessions.isEmpty { openLocalTab(tabbed: false) }
        }
        for session in sessions where !closingSessions.contains(session) {
            showLocal(session, tabbed: true)
        }
        let gone = controllers.filter { controller in
            controller.connection === local && controller.session.map { !sessions.contains($0) } ?? false
        }
        for controller in gone { controller.window?.close() }
        // The service lost every shell (it stopped): a fresh one, rather than no window.
        if !gone.isEmpty, controllers.isEmpty { openLocalTab(tabbed: false) }
    }

    private func openLocalTab(tabbed: Bool) {
        guard let local = LocalService.shared.connection else { return }
        local.openTab(cols: 80, rows: 24) { [weak self] session in self?.showLocal(session, tabbed: tabbed) }
    }

    /// A window for one of the service's sessions, unless one shows it already.
    private func showLocal(_ session: UInt64, tabbed: Bool) {
        guard let local = LocalService.shared.connection,
            !controllers.contains(where: { $0.connection === local && $0.session == session })
        else { return }
        let controller = TerminalWindowController(remote: (local, session))
        controller.onClose = { [weak self] closed in
            guard let self else { return }
            self.controllers.removeAll { $0 === closed }
            if let session = closed.session { self.closingSessions.insert(session) }
        }
        controllers.append(controller)
        guard let window = controller.window else { return }
        if tabbed, let host = NSApp.keyWindow ?? controllers.dropLast().last?.window,
            host.tabbingIdentifier == TerminalWindowController.tabbingIdentifier
        {
            host.addTabbedWindow(window, ordered: .above)
        } else if !tabbed, let last = NSApp.keyWindow {
            window.tabbingMode = .disallowed
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(controller.terminal)
        window.tabbingMode = .automatic
        controller.terminal.drawFirstFrame()
        Perf.mark("window-ordered-front")
    }

    @discardableResult
    private func openWindow(tabbedWith host: NSWindow?) -> TerminalWindowController {
        let controller = TerminalWindowController()
        controller.onClose = { [weak self] closed in
            self?.controllers.removeAll { $0 === closed }
        }
        controllers.append(controller)
        guard let window = controller.window else { return controller }
        if let host {
            host.addTabbedWindow(window, ordered: .above)
        } else if let last = NSApp.keyWindow {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        controller.terminal.drawFirstFrame()
        return controller
    }

    /// A tab here showing a session of another computer.
    private func openRemoteTab(_ connection: RemoteConnection, _ session: UInt64) {
        guard !connection.isClosed else { return }
        let controller = TerminalWindowController(remote: (connection, session))
        controller.onClose = { [weak self] closed in self?.controllers.removeAll { $0 === closed } }
        controllers.append(controller)
        guard let window = controller.window else { return }
        if let host = NSApp.keyWindow, host.tabbingIdentifier == TerminalWindowController.tabbingIdentifier {
            host.addTabbedWindow(window, ordered: .above)
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        controller.terminal.drawFirstFrame()
    }

    /// How long ending every tab may take before the app quits anyway.
    private static let endTabsWait: TimeInterval = 2

    /// Quitting leaves this Mac's tabs running in the service (DESIGN section 3): the app says so
    /// first, and offers to end them (owner, 2026-12-19).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Perf.isEnabled, Settings.shared.asksBeforeQuitting, let local = LocalService.shared.connection,
            local.status == .connected
        else { return .terminateNow }
        let tabs = local.tabs
        guard !tabs.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit AgentTerm?")
        alert.informativeText =
            tabs.count == 1
            ? String(
                localized:
                    "1 tab keeps running in the background, with its programs. Opening AgentTerm again brings it back."
            )
            : String(
                localized:
                    "\(tabs.count) tabs keep running in the background, with their programs. Opening AgentTerm again brings them back."
            )
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(
            withTitle: tabs.count == 1
                ? String(localized: "End the Tab and Quit") : String(localized: "End All Tabs and Quit")
        )
        .hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don't ask again")
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on, answer != .alertThirdButtonReturn {
            Settings.shared.asksBeforeQuitting = false
        }
        switch answer {
        case .alertFirstButtonReturn:
            return .terminateNow
        case .alertSecondButtonReturn:
            endEveryTab(of: local)
            return .terminateLater
        default:
            return .terminateCancel
        }
    }

    /// Ends every tab's shell, then quits once the service's list is empty, or after a short wait.
    private func endEveryTab(of local: RemoteConnection) {
        isEndingEveryTab = true
        for tab in local.tabs { local.closeTab(tab.session) }
        let deadline = Date().addingTimeInterval(Self.endTabsWait)
        func check() {
            if local.tabs.isEmpty || Date() >= deadline {
                if !local.tabs.isEmpty { NSLog("AgentTerm: \(local.tabs.count) tabs had not ended when the app quit") }
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { check() } }
        }
        check()
    }

    @objc func showPairing(_ sender: Any?) {
        PairWindowController.shared.show()
    }

    @objc func newWindow(_ sender: Any?) {
        if LocalService.shared.connection != nil, hasListedLocalTabs {
            openLocalTab(tabbed: false)
            return
        }
        // A new window, not a tab, even when the system prefers tabs.
        let controller = TerminalWindowController()
        controller.window?.tabbingMode = .disallowed
        controller.onClose = { [weak self] closed in self?.controllers.removeAll { $0 === closed } }
        controllers.append(controller)
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
        controller.window?.tabbingMode = .automatic
    }

    @objc func newTab(_ sender: Any?) {
        if LocalService.shared.connection != nil, hasListedLocalTabs {
            openLocalTab(tabbed: true)
            return
        }
        openWindow(tabbedWith: NSApp.keyWindow)
    }

    /// Shows the tab numbered by the item's tag (1 to 9) in the key window, if there is one.
    @objc func showTab(_ sender: NSMenuItem) {
        guard let window = NSApp.keyWindow else { return }
        let tabs = window.tabbedWindows ?? [window]
        guard sender.tag >= 1, sender.tag <= tabs.count else { return }
        tabs[sender.tag - 1].makeKeyAndOrderFront(nil)
    }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    @objc func showService(_ sender: Any?) {
        ServiceWindowController.shared.show()
    }

    @objc func showRemote(_ sender: Any?) {
        RemoteWindowController.shared.showPairing()
    }

    @objc func biggerFont(_ sender: Any?) { Settings.shared.fontSize += 1 }
    @objc func smallerFont(_ sender: Any?) { Settings.shared.fontSize -= 1 }
    @objc func defaultFontSize(_ sender: Any?) { Settings.shared.fontSize = Settings.defaultFontSize }

    private func settingsChanged() {
        for controller in controllers {
            controller.window?.appearance = Settings.shared.nsAppearance
        }
        // After every view has taken the new font: they observe the same notification.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                GlyphAtlas.forget(keeping: self.controllers.map { $0.terminal.atlas })
            }
        }
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command)
            -> NSMenuItem
        {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item
        }
        let appName = "AgentTerm"
        submenu(
            appName,
            [
                item("About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
                .separator(),
                item("Settings…", #selector(showSettings(_:)), ","),
                .separator(),
                item("Pair Device…", #selector(showRemote(_:)), ""),
                item("Pair with Another Computer…", #selector(showPairing(_:)), ""),
                item("Background Service…", #selector(showService(_:)), ""),
                .separator(),
                item("Hide \(appName)", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
                .separator(),
                item("Quit \(appName)", #selector(NSApplication.terminate(_:)), "q"),
            ])
        submenu(
            "Shell",
            [
                item("New Window", #selector(newWindow(_:)), "n"),
                item("New Tab", #selector(newTab(_:)), "t"),
                .separator(),
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
            ])
        submenu(
            "Edit",
            [
                item("Copy", #selector(TerminalView.copy(_:)), "c"),
                item("Paste", #selector(TerminalView.paste(_:)), "v"),
                item("Select All", #selector(TerminalView.selectAll(_:)), "a"),
                .separator(),
                item("Find…", #selector(TerminalView.showFind(_:)), "f"),
                item("Find Next", #selector(TerminalView.findNext(_:)), "g"),
                item("Find Previous", #selector(TerminalView.findPrevious(_:)), "g", [.command, .shift]),
            ])
        submenu(
            "View",
            [
                item("Bigger", #selector(biggerFont(_:)), "+"),
                item("Smaller", #selector(smallerFont(_:)), "-"),
                item("Default Size", #selector(defaultFontSize(_:)), "0"),
            ])
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        windowMenu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        windowMenu.addItem(.separator())
        windowMenu.addItem(item("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "{"))
        windowMenu.addItem(item("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), "}"))
        // ⌘1 to ⌘9 show the first nine tabs of the window; later tabs have no shortcut (owner,
        // 2026-12-19). The items stay out of sight: nine of them would crowd the menu.
        for number in 1...9 {
            let tabItem = item("Show Tab \(number)", #selector(showTab(_:)), "\(number)")
            tabItem.tag = number
            tabItem.isHidden = true
            tabItem.allowsKeyEquivalentWhenHidden = true
            windowMenu.addItem(tabItem)
        }
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        return main
    }
}

Perf.mark("main")
// Only measured runs keep their shells in the app; the service holds the others'.
if Perf.isEnabled { TerminalView.prestartSession() }
// Compiling the shaders takes milliseconds: done while AppKit starts, not when the window draws.
Thread { _ = MetalContext.shared }.start()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
