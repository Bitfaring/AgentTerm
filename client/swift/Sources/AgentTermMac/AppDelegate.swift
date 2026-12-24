import AgentTermKit
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private static let smallest = NSSize(width: 560, height: 360)
    private static let usual = NSSize(width: 1180, height: 760)

    private var model: WindowModel?
    private var window: NSWindow?
    private var terminal: TerminalView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A key that is held repeats, as in every terminal, in place of a list of accents.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        NSApp.mainMenu = MainMenu.make(self)
        guard let folder = Core.folder else { return fail("This account has no folder for AgentTerm's data.") }
        guard let model = WindowModel(folder: folder) else { return fail("AgentTerm's core did not start.") }
        let terminal = TerminalView(model: model)
        model.terminal = terminal
        (self.model, self.terminal) = (model, terminal)
        let window = Self.makeWindow(model, terminal)
        window.delegate = self
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if !model.start(folder: folder) { fail("AgentTerm's core did not start.") }
    }

    private func fail(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = Words.app
        alert.informativeText = reason
        alert.runModal()
        NSApp.terminate(nil)
    }

    static func makeWindow(_ model: WindowModel, _ terminal: TerminalView) -> NSWindow {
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
        let content = NSHostingView(rootView: RootView(model: model, terminal: terminal))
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

    func windowDidBecomeKey(_ notification: Notification) { keyChanged() }
    func windowDidResignKey(_ notification: Notification) { keyChanged() }
    func windowWillClose(_ notification: Notification) { model?.remember() }

    private func keyChanged() {
        // A dialog of the window's takes the keys, and the user is still at the window.
        model?.isActive = NSApp.isActive && window?.isVisible == true && window?.isMiniaturized == false
        terminal?.windowKeyChanged()
    }

    func applicationDidBecomeActive(_ notification: Notification) { keyChanged() }
    func applicationDidResignActive(_ notification: Notification) { keyChanged() }
    func applicationWillTerminate(_ notification: Notification) { model?.remember() }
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
        model?.start(nil)
    }
    @objc func openFolder(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        model?.chooseFolder()
    }
    @objc func closeTab(_ sender: Any?) {
        guard let model, let window else { return }
        if model.shown.center != nil || model.state.shown != nil { model.closeTab() } else { window.performClose(sender) }
    }
    @objc func nextTab(_ sender: Any?) { model?.openTab(by: 1) }
    @objc func previousTab(_ sender: Any?) { model?.openTab(by: -1) }
    @objc func openTab(_ sender: NSMenuItem) { model?.openTab(at: sender.tag) }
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
        guard let model, window?.attachedSheet == nil else { return false }
        return switch item.action {
        case #selector(pairDevice): model.state.isHere
        case #selector(nextTab), #selector(previousTab): model.state.sessions.count > 1
        default: true
        }
    }
}
