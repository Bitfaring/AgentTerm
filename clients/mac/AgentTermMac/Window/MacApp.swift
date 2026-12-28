import AgentTermClient
import AgentTermFirebase
import AgentTermProtocol
import AgentTermTelemetry
import AppKit

@main
@MainActor
enum MacApp {
    static func main() {
        // Only when measuring (#21): notes when the main thread was held up.
        MainThreadWatch.startIfAsked()
        // Before anything is shown: the question about crash reports
        // depends on whether this build can report at all.
        FirebaseSink.start()
        Telemetry.shared.record(.appOpen)
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var mainWindow: MainWindow?
    // periphery:ignore - held for as long as the app runs: it keeps the menus right
    private var menu: MainMenu?
    // periphery:ignore - held for as long as the app runs: without it the icon goes
    private var icon: MenuBarIcon?
    /// For the UI tests on a Mac someone works at: the window is shown, and
    /// the keyboard stays with the app they are in.
    private static let staysBehind = ProcessInfo.processInfo.environment["AGENTTERM_STAY_BEHIND"] != nil

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Needed when started with `swift run` instead of from an app bundle.
        NSApp.setActivationPolicy(.regular)
        let model = AppModel()
        self.model = model
        menu = MainMenu(model: model) { [weak self] in self?.showWindow() }
        // Before the launch is over: the session's lines that came while the
        // window was put together are in its first picture.
        showWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model else { return }
        icon = MenuBarIcon(model: model) { [weak self] in self?.showWindow() }
        if !Self.staysBehind { NSApp.activate(ignoringOtherApps: true) }
    }

    /// The window in front: opened again if it was closed. Back in the Dock,
    /// then the window, then in front of other apps.
    private func showWindow() {
        guard let model else { return }
        NSApp.setActivationPolicy(.regular)
        if mainWindow == nil { mainWindow = MainWindow(model: model) { [weak self] in self?.windowClosed() } }
        mainWindow?.show(behind: Self.staysBehind)
        if !Self.staysBehind { NSApp.activate(ignoringOtherApps: true) }
    }

    private func windowClosed() {
        // Not within its own closing, which still uses it.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.mainWindow = nil
            // With the window closed and the app living in the menu bar, the
            // Dock icon goes too, as it does for other menu bar apps.
            if MenuBarMode.isOn { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// Closing the window quits, unless the app is set to stay in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !MenuBarMode.isOn }

    /// Opened again from the Dock, Launchpad or the Finder: back to a normal
    /// app, with its window (#182).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    /// Takes the session the iPhone had in front.
    func application(_ application: NSApplication, continue activity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard activity.activityType == SessionHandoff.activityType, let handoff = SessionHandoff(activity.userInfo) else { return false }
        showWindow()
        model?.open(handoff)
        return true
    }
}
