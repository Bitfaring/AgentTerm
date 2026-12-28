import AgentTermProtocol
import AppKit

/// Whether AgentTerm stays in the menu bar when its window is closed.
enum MenuBarMode {
    static let key = "staysInMenuBar"
    static let defaultValue = true
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue }
}

/// The icon in the menu bar, while the setting is on, and what it opens: the
/// way back to the window, the sessions that are running, and Quit.
@MainActor
final class MenuBarIcon: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let showWindow: () -> Void
    private var item: NSStatusItem?
    private var setting: NSObjectProtocol?
    private var visible: NSKeyValueObservation?

    init(model: AppModel, showWindow: @escaping () -> Void) {
        self.model = model
        self.showWindow = showWindow
        super.init()
        setting = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        follow()
    }

    isolated deinit {
        if let setting { NotificationCenter.default.removeObserver(setting) }
    }

    private func follow() {
        if MenuBarMode.isOn, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(
                systemSymbolName: AppChannel.current == .release ? "terminal.fill" : "terminal", accessibilityDescription: AppChannel.current.appName)
            // Dragged out of the menu bar, it is turned off.
            item.behavior = .removalAllowed
            item.isVisible = true
            item.button?.setAccessibilityLabel(AppChannel.current.appName)
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            visible = item.observe(\.isVisible, options: [.new]) { _, change in
                if change.newValue == false { UserDefaults.standard.set(false, forKey: MenuBarMode.key) }
            }
            self.item = item
        } else if !MenuBarMode.isOn, let item {
            visible = nil
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    /// Made when it is opened: nothing of it follows the model until then.
    func menuNeedsUpdate(_ menu: NSMenu) { menu.show(entries) }

    /// An item that needs the window.
    private func inWindow(_ title: String, isOn: Bool = true, _ action: @escaping () -> Void) -> MenuEntry {
        MenuEntry(title: title, isOn: isOn) { [showWindow] in
            showWindow()
            action()
        }
    }

    private var entries: [MenuEntry] {
        let model = model
        var entries = [inWindow("Open \(AppChannel.current.appName)") {}, .separator]
        if model.sessions.isEmpty {
            entries.append(.note("No sessions running"))
        } else {
            entries.append(.note(model.sessions.count == 1 ? "1 session running" : "\(model.sessions.count) sessions running"))
            entries += model.sessions.map { session in
                inWindow(session.displayName) {
                    model.show(.sessions, toggling: false)
                    model.select(session: session)
                }
            }
        }
        entries.append(.separator)
        entries += model.installedAgents.map { agent in inWindow("New \(agent.name)") { model.launch(agent) } }
        entries.append(inWindow("New Shell") { model.launch(nil) })
        if let keepAwake = model.keepAwake {
            entries += [.separator, MenuEntry(title: "Keep Mac Awake", isChecked: keepAwake) { model.setKeepAwake(!keepAwake) }]
            if keepAwake, let until = model.keepAwakeOptions.until {
                entries.append(.note("Until \(until.formatted(date: .omitted, time: .shortened))"))
            }
        }
        return entries + [
            .separator,
            inWindow("Pair Device…", isOn: !model.isRemote) { model.showPairing = true },
            inWindow("Settings and Permissions…") { model.show(.settings, toggling: false) },
            .separator,
            // Another Mac's host is restarted on that Mac.
            inWindow("Restart Host…", isOn: !model.isRemote) { model.isAskingToRestartHost = true },
            MenuEntry(title: "Quit \(AppChannel.current.appName)", key: "q") { NSApp.terminate(nil) },
        ]
    }
}
