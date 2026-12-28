import AgentTermProtocol
import AgentTermTerminal
import AppKit

/// The app's menus. What of them follows the model is brought up to date
/// with it, so that a shortcut does what the window shows.
@MainActor
final class MainMenu {
    private let model: AppModel
    private let showWindow: () -> Void
    private let file = NSMenu(title: "File")
    private let view = NSMenu(title: "View")
    private let tab = NSMenu(title: "Tab")
    private var viewItems: [EntryItem] = []
    // periphery:ignore - held for as long as the menus are to follow the model
    private var observer: ModelObserver?

    init(model: AppModel, showWindow: @escaping () -> Void) {
        self.model = model
        self.showWindow = showWindow
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
        let bar = NSMenu()
        for menu in [appMenu(name), file, Self.editMenu(), view, tab, Self.windowMenu(), Self.helpMenu(name)] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        update()
        NSApp.mainMenu = bar
        observer = ModelObserver([model.objectWillChange, model.front.objectWillChange]) { [weak self] in self?.update() }
    }

    private func update() {
        file.show(fileEntries)
        tab.show(tabEntries)
        // AppKit adds items of its own to this one, after these.
        let entries = viewEntries
        if viewItems.isEmpty {
            for entry in entries {
                if entry.isSeparator {
                    view.addItem(.separator())
                } else {
                    let item = EntryItem(entry)
                    viewItems.append(item)
                    view.addItem(item)
                }
            }
        } else {
            for (item, entry) in zip(viewItems, entries.filter { !$0.isSeparator }) { item.show(entry) }
        }
    }

    // MARK: The app's own

    private func appMenu(_ name: String) -> NSMenu {
        let menu = NSMenu(title: name)
        menu.addItem(withTitle: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        // Settings is a place in the window, not a window of its own.
        menu.addItem(
            EntryItem(
                MenuEntry(title: "Settings…", key: ",") { [weak self] in
                    self?.showWindow()
                    self?.model.show(.settings, toggling: false)
                }))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    // MARK: File

    private var fileEntries: [MenuEntry] {
        var entries = [MenuEntry(title: "New Shell", key: "t") { [model] in model.launch(nil) }]
        for (index, agent) in model.installedAgents.enumerated() {
            entries.append(MenuEntry(title: "New \(agent.name)", key: index < 9 ? "\(index + 1)" : "", modifiers: [.command, .shift]) { [model] in model.launch(agent) })
        }
        return entries + [.separator, MenuEntry(title: "Add Folder…", key: "o") { [model] in model.addFolder() }]
    }

    // MARK: Edit

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        menu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    // MARK: View

    private static func arrow(_ key: Int) -> String { String(UnicodeScalar(key).map(Character.init) ?? " ") }

    private var viewEntries: [MenuEntry] {
        let parts = model.shownParts
        let looks = model.looks
        // Moving the keyboard between the tabs on show, when the window
        // shows several (#69): Option and Command with the arrow to where it goes.
        func keyboard(_ title: String, _ key: Int, _ part: SplitPart) -> MenuEntry {
            MenuEntry(title: title, key: Self.arrow(key), modifiers: [.command, .option], isOn: parts.count > 1 && parts.contains(part)) { [model] in model.focusPart(part) }
        }
        return [
            keyboard("Keyboard to the Left", NSLeftArrowFunctionKey, .main),
            keyboard("Keyboard to the Right", NSRightArrowFunctionKey, .right),
            keyboard("Keyboard Below", NSDownArrowFunctionKey, .below),
            .separator,
            MenuEntry(title: "Bigger Text", key: "+", isOn: looks.fontSize < TerminalLooks.fontSizes.upperBound) { looks.changeFontSize(by: 1) },
            MenuEntry(title: "Smaller Text", key: "-", isOn: looks.fontSize > TerminalLooks.fontSizes.lowerBound) { looks.changeFontSize(by: -1) },
            MenuEntry(title: "Actual Size", key: "0", isOn: looks.fontSize != TerminalLooks.defaultFontSize) { looks.changeFontSize(by: nil) },
            .separator,
            MenuEntry(title: model.showSidebar ? "Hide Folders" : "Show Folders", key: "s", modifiers: [.command, .control]) { [model] in model.showSidebar.toggle() },
        ]
    }

    // MARK: Tab

    /// The tabs of the middle pane as menu items.
    private var tabEntries: [MenuEntry] {
        // Command and a number shows the tab in that place.
        let names = model.visibleTabs.map(model.tabName).prefix(9)
        var entries = names.enumerated().map { index, name in
            MenuEntry(title: name, key: "\(index + 1)") { [model] in model.selectTab(number: index + 1) }
        }
        if !names.isEmpty { entries.append(.separator) }
        let several = model.tabCount > 1
        let front = model.frontTabID
        let isPinned = front.map(model.tabLayout.isPinned) == true
        // What closes many tabs closes those of the pane the keyboard is
        // in (#69): the ones the user sees there.
        let pane = model.paneLayout.focused
        let others = AppModel.CloseRequest(keepTab: front, pane: pane), all = AppModel.CloseRequest(pane: pane)
        return entries + [
            MenuEntry(title: "Next Tab", key: "]", modifiers: [.command, .shift], isOn: several) { [model] in model.selectTab(offset: 1) },
            MenuEntry(title: "Previous Tab", key: "[", modifiers: [.command, .shift], isOn: several) { [model] in model.selectTab(offset: -1) },
            .separator,
            MenuEntry(title: isPinned ? "Unpin Tab" : "Pin Tab", isOn: front != nil) { [model] in if let front { model.setTabPinned(front, !isPinned) } },
            MenuEntry(title: "Move Tab Left", key: "[", modifiers: [.command, .control, .shift], isOn: several) { [model] in if let front { model.moveTab(front, by: -1) } },
            MenuEntry(title: "Move Tab Right", key: "]", modifiers: [.command, .control, .shift], isOn: several) { [model] in if let front { model.moveTab(front, by: 1) } },
            .separator,
            MenuEntry(title: model.dictation.session == nil ? DictationWords.start : DictationWords.stop, key: "d", modifiers: [.command, .shift], isOn: Dictation.isThere && front != nil) {
                [model] in model.toggleDictation()
            },
            MenuEntry(title: model.reader.isReading ? SpokenWords.stop : SpokenWords.start, key: "r", modifiers: [.command, .shift], isOn: model.reader.isReading || model.answerInFront != nil) {
                [model] in model.toggleReading()
            },
            .separator,
            MenuEntry(title: "End Session", key: "w", isOn: model.selectedSession != nil) { [model] in model.closeFrontTab() },
            MenuEntry(title: model.asksToClose(others) ? "Close Other Tabs…" : "Close Other Tabs", isOn: several) { [model] in model.closeTabs(others) },
            MenuEntry(title: model.asksToClose(all) ? "Close All Tabs…" : "Close All Tabs", isOn: model.tabCount > 0) { [model] in model.closeTabs(all) },
        ]
    }

    // MARK: Window and Help

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = menu
        return menu
    }

    private static func helpMenu(_ name: String) -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(withTitle: "\(name) Help", action: #selector(NSApplication.showHelp(_:)), keyEquivalent: "?")
        NSApp.helpMenu = menu
        return menu
    }
}
