import AgentTermKit
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private static let smallest = NSSize(width: 560, height: 360)
    private static let usual = NSSize(width: 1180, height: 760)

    /// A window, what it shows and the terminals of its halves.
    private struct Main {
        let model: WindowModel
        let window: NSWindow
        let terminals: [TerminalView]
    }

    /// The one that was used last is at the end. The last one there is stays when it is closed.
    private var mains: [Main] = []
    private var model: WindowModel? { mains.last?.model }
    private var window: NSWindow? { mains.last?.window }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A key that is held repeats, as in every terminal, in place of a list of accents.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        NSApp.mainMenu = MainMenu.make(self)
        if let problem = openWindow() { return fail(problem) }
        NSApp.activate()
    }

    /// Says why it could not be.
    private func openWindow(in beginning: Beginning? = nil) -> String? {
        guard let folder = Core.folder else { return "This account has no folder for AgentTerm's data." }
        guard let model = WindowModel(folder: folder) else { return "AgentTerm's core did not start." }
        let terminals = Side.allCases.map { TerminalView(model: model, side: $0) }
        model.openWindow = { [weak self] in self?.openAnother(in: $0) }
        let window = Self.makeWindow(model, terminals)
        window.delegate = self
        if let last = mains.last?.window, last.isVisible {
            let corner = window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY))
            window.setFrameTopLeftPoint(corner)
        }
        mains.append(Main(model: model, window: window, terminals: terminals))
        window.makeKeyAndOrderFront(nil)
        return model.start(folder: folder, in: beginning) ? nil : "AgentTerm's core did not start."
    }

    private func fail(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = Words.app
        alert.informativeText = reason
        alert.runModal()
        NSApp.terminate(nil)
    }

    static func makeWindow(_ model: WindowModel, _ terminals: [TerminalView]) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: usual),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.title = Words.app
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // Empty: with one, AppKit puts the window's own buttons in the middle of a bar this high.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Theme.canvas)
        window.contentMinSize = smallest
        let content = NSHostingView(rootView: RootView(model: model, terminals: terminals))
        // The window's size is the user's, not that of what is in it.
        content.sizingOptions = []
        window.contentView = content
        window.center()
        if let place = model.settings.place, place.count == 4 {
            let frame = NSRect(x: place[0], y: place[1], width: place[2] - place[0], height: place[3] - place[1])
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                window.setFrame(frame, display: false)
            }
        }
        model.window = window
        return window
    }

    // The window

    func windowDidBecomeKey(_ notification: Notification) {
        if let place = place(of: notification) {
            let main = mains.remove(at: place)
            mains.append(main)
        }
        keyChanged()
    }
    func windowDidResignKey(_ notification: Notification) { keyChanged() }

    func windowWillClose(_ notification: Notification) {
        guard let place = place(of: notification) else { return }
        mains[place].model.remember()
        guard mains.count > 1 else { return }
        let closed = mains.remove(at: place)
        // Its sessions go on, and nobody looks at them from here.
        closed.model.leave()
        // Held until AppKit is done with it.
        Task { closed.window.contentView = nil }
    }

    private func place(of notification: Notification) -> Int? {
        mains.firstIndex { $0.window === notification.object as? NSWindow }
    }

    private func keyChanged() {
        for main in mains {
            // A dialog of the window's takes the keys, and the user is still at the window.
            let isLast = main.window === window
            main.model.isActive = NSApp.isActive && isLast && main.window.isVisible && !main.window.isMiniaturized
            main.terminals.forEach { $0.windowKeyChanged() }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { keyChanged() }
    func applicationDidResignActive(_ notification: Notification) { keyChanged() }
    func applicationWillTerminate(_ notification: Notification) { mains.forEach { $0.model.remember() } }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window?.makeKeyAndOrderFront(nil) }
        return true
    }

    /// A pairing link that was clicked. It may be anybody's: the user still says to pair.
    func application(_ application: NSApplication, open urls: [URL]) {
        window?.makeKeyAndOrderFront(nil)
        if let link = urls.first?.absoluteString { model?.addComputer(link: link) }
    }

    // The menu

    @objc func newTerminal(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        model?.start(.terminal)
    }
    @objc func openFolder(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        model?.chooseFolder()
    }
    @objc func newWindow(_ sender: Any?) { openAnother() }

    private func openAnother(in beginning: Beginning? = nil) {
        // It begins as the one in use is now.
        model?.remember()
        if let problem = openWindow(in: beginning) { model?.say(problem) }
    }

    @objc func closeTab(_ sender: Any?) {
        guard let model, let window else { return }
        if model.shown.center != nil || model.shown.half?.onScreen.shown != nil { model.closeTab() } else { window.performClose(sender) }
    }
    @objc func nextTab(_ sender: Any?) { model?.openTab(by: 1) }
    @objc func previousTab(_ sender: Any?) { model?.openTab(by: -1) }
    @objc func openTab(_ sender: NSMenuItem) { model?.openTab(at: sender.tag) }
    @objc func splitRight(_ sender: Any?) { model?.split(by: .sideBySide) }
    @objc func splitDown(_ sender: Any?) { model?.split(by: .stacked) }
    @objc func otherHalf(_ sender: Any?) { if let model { model.turn(to: model.shown.side.other) } }
    @objc func showOptions(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        model?.show(.options)
    }
    @objc func toggleList(_ sender: Any?) { model?.settings.isListOpen.toggle() }
    @objc func togglePanel(_ sender: Any?) { model?.settings.isPanelOpen.toggle() }
    @objc func larger(_ sender: Any?) { model?.settings.fontSize += 1 }
    @objc func smaller(_ sender: Any?) { model?.settings.fontSize -= 1 }
    @objc func usualSize(_ sender: Any?) { model?.useUsualFontSize() }
    @objc func pairDevice(_ sender: Any?) { model?.pairDevice() }
    @objc func addComputer(_ sender: Any?) { model?.addComputer() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(newWindow) { return true }
        guard let model, window?.attachedSheet == nil else { return false }
        return switch item.action {
        case #selector(pairDevice): model.state.isHere
        case #selector(nextTab), #selector(previousTab): (model.shown.half?.tabs.count ?? 0) > 1
        case #selector(splitRight): isSplit(item, by: .sideBySide, or: Words.splitRight, in: model)
        case #selector(splitDown): isSplit(item, by: .stacked, or: Words.splitDown, in: model)
        case #selector(otherHalf): model.shown.split != nil
        default: true
        }
    }
    /// The item of the way the window is split already makes it one again, and says so.
    private func isSplit(_ item: NSMenuItem, by axis: Shown.Axis, or name: String, in model: WindowModel) -> Bool {
        item.title = model.shown.split?.axis == axis ? Words.join : name
        return model.shown.canSplit
    }
}
