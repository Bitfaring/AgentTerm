import AppKit

/// A window holding one terminal. Tabs are the system's window tabs.
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    static let tabbingIdentifier = "AgentTerm.terminal"
    let terminal: TerminalView
    var onClose: ((TerminalWindowController) -> Void)?

    init(cwd: String? = nil) {
        terminal = TerminalView(cwd: cwd)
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
        super.init(window: window)
        window.delegate = self
        window.initialFirstResponder = terminal
        terminal.onTitleChange = { [weak window] title in
            window?.title = title.isEmpty ? "AgentTerm" : title
        }
        terminal.onExit = { [weak window] in window?.close() }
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
        openWindow(tabbedWith: nil)
        NSApp.activate()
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
        return controller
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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
