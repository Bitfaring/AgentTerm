import AgentTermKit
import AppKit

@MainActor
enum MainMenu {
    static func make(_ target: AppDelegate) -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            menu.items = items
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        /// For whoever has the keys, or `target` when it is the app's.
        func item(
            _ title: String, _ action: Selector?, _ key: String = "", _ held: NSEvent.ModifierFlags = .command,
            for target: AnyObject? = nil, tag: Int = 0
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            (item.keyEquivalentModifierMask, item.target, item.tag) = (held, target, tag)
            return item
        }
        func line() -> NSMenuItem { .separator() }

        _ = menu(
            Words.app,
            [
                item("About \(Words.app)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(),
                item("\(Words.options)…", #selector(AppDelegate.showOptions), ",", for: target), line(),
                item("Hide \(Words.app)", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(),
                item("Quit \(Words.app)", #selector(NSApplication.terminate(_:)), "q"),
            ])
        _ = menu(
            "Shell",
            [
                item(Words.newTerminal, #selector(AppDelegate.newTerminal), "t", for: target),
                item(Words.openFolder, #selector(AppDelegate.openFolder), "o", for: target),
                item(Words.newWindow, #selector(AppDelegate.newWindow), "n", for: target), line(),
                item(Words.pair, #selector(AppDelegate.pairDevice), for: target),
                item(Words.addComputer, #selector(AppDelegate.addComputer), for: target), line(),
                item("Close Tab", #selector(AppDelegate.closeTab), "w", for: target),
                item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
            ])
        _ = menu(
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), line(),
                item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ])
        _ = menu(
            "View",
            [
                item(Words.sessions, #selector(AppDelegate.toggleList), "b", for: target),
                item(Words.panel, #selector(AppDelegate.togglePanel), "b", [.command, .option], for: target), line(),
                item(Words.splitRight, #selector(AppDelegate.splitRight), "d", for: target),
                item(Words.splitDown, #selector(AppDelegate.splitDown), "d", [.command, .shift], for: target),
                item(Words.otherHalf, #selector(AppDelegate.otherHalf), "]", for: target), line(),
                item("Larger", #selector(AppDelegate.larger), "+", for: target),
                item("Smaller", #selector(AppDelegate.smaller), "-", for: target),
                item("Actual Size", #selector(AppDelegate.usualSize), "0", for: target), line(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ])
        let tabs = (0..<9).map {
            item("Tab \($0 + 1)", #selector(AppDelegate.openTab(_:)), "\($0 + 1)", for: target, tag: $0)
        }
        NSApp.windowsMenu = menu(
            "Window",
            [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))), line(),
                item("Next Tab", #selector(AppDelegate.nextTab), "\t", .control, for: target),
                item("Previous Tab", #selector(AppDelegate.previousTab), "\u{19}", [.control, .shift], for: target),
                line(),
            ] + tabs)
        return main
    }
}
