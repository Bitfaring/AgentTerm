import AppKit

/// A window holding one terminal. Tabs are the system's window tabs.
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    static let tabbingIdentifier = "AgentTerm.terminal"
    let terminal: TerminalView
    var onClose: ((TerminalWindowController) -> Void)?
    private var closeObserver: NSObjectProtocol?

    isolated deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    init(cwd: String? = nil, remote: (connection: RemoteConnection, session: UInt64)? = nil) {
        terminal = TerminalView(cwd: cwd, remote: remote)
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
        window.addTitlebarAccessoryViewController(RemoteTitlebarButtons())
        // A remote tab says whose it is.
        let computer = remote.map { " — \($0.connection.computer?.name ?? $0.connection.hostName)" } ?? ""
        terminal.onTitleChange = { [weak window] title in
            window?.title = (title.isEmpty ? "AgentTerm" : title) + computer
        }
        if !computer.isEmpty { window.title = "AgentTerm" + computer }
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

    func windowWillClose(_ notification: Notification) {
        terminal.close()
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
    private let remoteMenu = RemoteMenu.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        Perf.mark("did-finish-launching")
        NSApp.mainMenu = makeMainMenu()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
        openWindow(tabbedWith: nil)
        Perf.mark("window-ordered-front")
        RemoteHost.shared.onOpenTab = { [weak self] in
            guard let self else { return }
            self.openWindow(tabbedWith: NSApp.keyWindow ?? self.controllers.last?.window)
        }
        RemoteHost.shared.startIfEnabled()
        remoteMenu.openTab = { [weak self] connection, session in
            self?.openRemoteTab(connection, session)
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
        if !hasVisibleWindows { openWindow(tabbedWith: nil) }
        return true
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

    @objc func showPairing(_ sender: Any?) {
        PairWindowController.shared.show()
    }

    @objc func newWindow(_ sender: Any?) {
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
        openWindow(tabbedWith: NSApp.keyWindow)
    }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    @objc func showRemote(_ sender: Any?) {
        RemoteWindowController.shared.show()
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
        let remote = NSMenuItem(title: "Remote", action: nil, keyEquivalent: "")
        let remoteSubmenu = NSMenu(title: "Remote")
        remoteSubmenu.delegate = remoteMenu
        remote.submenu = remoteSubmenu
        main.addItem(remote)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        windowMenu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        windowMenu.addItem(.separator())
        windowMenu.addItem(item("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "{"))
        windowMenu.addItem(item("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), "}"))
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        return main
    }
}

Perf.mark("main")
TerminalView.prestartSession()
// Compiling the shaders takes milliseconds: done while AppKit starts, not when the window draws.
Thread { _ = MetalContext.shared }.start()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
