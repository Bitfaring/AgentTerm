import AgentTermClient
import AgentTermFirebase
import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI

@main
struct AgentTermApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    /// Stay in the menu bar when the window is closed, instead of quitting.
    @AppStorage(MenuBarMode.key) private var staysInMenuBar = MenuBarMode.defaultValue

    init() {
        // Only when measuring (#21): notes when the main thread was held up.
        MainThreadWatch.startIfAsked()
        // Before anything is shown: the question about crash reports
        // depends on whether this build can report at all.
        FirebaseSink.start()
        Telemetry.shared.record(.appOpen)
    }

    var body: some Scene {
        Window(AppChannel.current.appName, id: "main") {
            RootView()
                .modifier(MainWindowOpener())
                .environmentObject(model)
                .environmentObject(model.front)
                .preferredColorScheme(.dark)
                .frame(minWidth: 940, minHeight: 540)
        }
        .defaultSize(width: 1440, height: 860)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Shell") { model.launch(nil) }
                    .keyboardShortcut("t")
                ForEach(Array(model.installedAgents.enumerated()), id: \.element.id) { index, agent in
                    Button("New \(agent.name)") { model.launch(agent) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .shift])
                }
                Divider()
                Button("Add Folder…") { model.addFolder() }
                    .keyboardShortcut("o")
            }
            // Settings is a place in the window, not a window of its own.
            CommandGroup(replacing: .appSettings) {
                SettingsCommand(model: model)
            }
            // There is nothing to save.
            CommandGroup(replacing: .saveItem) {}
            CommandMenu("Tab") {
                TabCommands(model: model, front: model.front)
            }
            CommandGroup(after: .toolbar) {
                GroupItemCommands(model: model, front: model.front)
            }
            CommandGroup(after: .sidebar) {
                Button("Bigger Text") { model.looks.changeFontSize(by: 1) }
                    .keyboardShortcut("+")
                    .disabled(model.looks.fontSize >= TerminalLooks.fontSizes.upperBound)
                Button("Smaller Text") { model.looks.changeFontSize(by: -1) }
                    .keyboardShortcut("-")
                    .disabled(model.looks.fontSize <= TerminalLooks.fontSizes.lowerBound)
                Button("Actual Size") { model.looks.changeFontSize(by: nil) }
                    .keyboardShortcut("0")
                    .disabled(model.looks.fontSize == TerminalLooks.defaultFontSize)
                Divider()
                Button(model.showSidebar ? "Hide Folders" : "Show Folders") { model.showSidebar.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
            }
        }

        // The icon in the menu bar, while the setting is on.
        MenuBarExtra(AppChannel.current.appName, systemImage: AppChannel.current == .release ? "terminal.fill" : "terminal", isInserted: $staysInMenuBar) {
            MenuBarMenu(model: model)
        }

    }
}

/// Whether AgentTerm stays in the menu bar when its window is closed.
enum MenuBarMode {
    static let key = "staysInMenuBar"
    static let defaultValue = true
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue }
}

/// What the menu bar icon opens: the way back to the window, the sessions
/// that are running, and Quit.
private struct MenuBarMenu: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open \(AppChannel.current.appName)") { showWindow() }
        Divider()
        if model.sessions.isEmpty {
            Text("No sessions running")
        } else {
            Text(model.sessions.count == 1 ? "1 session running" : "\(model.sessions.count) sessions running")
            ForEach(model.sessions) { session in
                Button(session.displayName) {
                    showWindow()
                    model.show(.sessions, toggling: false)
                    model.select(session: session)
                }
            }
        }
        Divider()
        ForEach(model.installedAgents) { agent in
            Button("New \(agent.name)") {
                showWindow()
                model.launch(agent)
            }
        }
        Button("New Shell") {
            showWindow()
            model.launch(nil)
        }
        if let keepAwake = model.keepAwake {
            Divider()
            Toggle("Keep Mac Awake", isOn: Binding(get: { keepAwake }, set: { model.setKeepAwake($0) }))
            if keepAwake, let until = model.keepAwakeOptions.until {
                Text("Until \(until.formatted(date: .omitted, time: .shortened))")
            }
        }
        Divider()
        Button("Pair Device…") {
            showWindow()
            model.showPairing = true
        }
        .disabled(model.isRemote)
        Button("Settings and Permissions…") {
            showWindow()
            model.show(.settings, toggling: false)
        }
        Divider()
        Button("Quit \(AppChannel.current.appName)") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showWindow() {
        // Back in the Dock, then the window, then in front of other apps.
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// What may be sent to the developer (#48): a switch for each kind of
/// report, both on. A step of the onboarding (the owner's decision,
/// 2026-11-21), not a sheet of its own over it: answered by its Next, and
/// until it is answered nothing is sent.
struct ReportingChoices: View {
    @ObservedObject var preferences: TelemetryPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").font(.system(size: 22)).foregroundStyle(.blue)
                Text(TelemetryPreferences.Wording.screenTitle).font(.system(size: 16, weight: .semibold))
            }
            Text(TelemetryPreferences.Wording.screenIntro)
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            choice(TelemetryPreferences.Wording.crashTitle, TelemetryPreferences.Wording.questionDetail, $preferences.offersCrashReports, "reporting-crash")
            choice(TelemetryPreferences.Wording.usageTitle, TelemetryPreferences.Wording.usageDetail, $preferences.offersUsageStatistics, "reporting-usage")
            Text(TelemetryPreferences.Wording.screenFooter).font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
        // A group of its own, so that what is in it keeps its own names.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reporting-choices")
    }

    private func choice(_ title: String, _ detail: String, _ isOn: Binding<Bool>, _ id: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(MenuBarMode.key) private var staysInMenuBar = MenuBarMode.defaultValue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsHeader(symbol: "gearshape.fill", tint: .gray, title: "General", subtitle: "How \(AppChannel.current.appName) behaves on this Mac.")
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingSwitch(
                            "Stay in the menu bar when the window is closed", id: "menu-bar",
                            detail: staysInMenuBar ? "Closing the window leaves the app in the menu bar." : "Closing the window quits the app.",
                            help: "Sessions keep running either way: the host that holds them is a separate program. Quit from the menu bar's menu or with ⌘Q.",
                            isOn: $staysInMenuBar)
                        if let startAtLogin = model.startAtLogin {
                            Divider()
                            SettingSwitch(
                                "Start the host when you log in", id: "start-at-login",
                                detail: "Your iPhone reaches the Mac after a restart, without the app opened.",
                                help: "Only the host starts, with no window; the app uses it when you open it.",
                                isOn: Binding(get: { startAtLogin }, set: { model.setStartAtLogin($0) }))
                        }
                    }
                }
                SettingsCard {
                    // What the host tells while the app is behind (#66).
                    SettingSwitch(
                        NoticeWords.macToggle, id: "notify-on-mac",
                        detail: NoticeWords.macDetail,
                        help: NoticeWords.macHelp,
                        isOn: $model.notifyOnMac)
                }
                if let keepAwake = model.keepAwake {
                    SettingsCard {
                        SettingSwitch(
                            "Keep the Mac awake while sessions are running", id: "keep-awake",
                            detail: "So agents keep working and your iPhone can reach them.",
                            help: "Closing the lid still puts the Mac to sleep. With no session open the Mac sleeps as usual.",
                            isOn: Binding(get: { keepAwake }, set: { model.setKeepAwake($0) }))
                        KeepAwakeOptionsView(isOn: keepAwake)
                    }
                }
                SettingsCard {
                    HStack(spacing: 14) {
                        // The iPhone app has to be of a version that speaks the same protocol.
                        Text("\(AppVersion.current) · protocol \(agenttermProtocolVersion)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Spacer()
                        Link(destination: ProjectLinks.page) { Label("Project page", systemImage: "globe") }
                            .help(ProjectLinks.page.absoluteString)
                        Link(destination: ProjectLinks.source) { Label("Source", systemImage: "chevron.left.forwardslash.chevron.right") }
                            .help(ProjectLinks.source.absoluteString)
                    }
                    .font(.system(size: 12.5))
                }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .top)
            .frame(maxWidth: .infinity)
        }
    }
}

/// A switch with its name and one line under it; the rest on hover.
struct SettingSwitch: View {
    let title: String
    let id: String
    let detail: String
    let help: String
    @Binding var isOn: Bool

    init(_ title: String, id: String, detail: String, help: String, isOn: Binding<Bool>) {
        self.title = title
        self.id = id
        self.detail = detail
        self.help = help
        _isOn = isOn
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            // The switch itself is what VoiceOver and the tests press.
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
                .accessibilityLabel(title)
                .accessibilityIdentifier(id)
        }
        .help(help)
    }
}

/// How the Mac is kept awake: for how long, the display too, only on
/// power. The host keeps these, so the iPhone shows the same.
private struct KeepAwakeOptionsView: View {
    @EnvironmentObject private var model: AppModel
    let isOn: Bool

    private func binding<Value>(_ keyPath: WritableKeyPath<KeepAwakeOptions, Value>) -> Binding<Value> {
        Binding(
            get: { model.keepAwakeOptions[keyPath: keyPath] },
            set: {
                var options = model.keepAwakeOptions
                options[keyPath: keyPath] = $0
                model.setKeepAwakeOptions(options)
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider().padding(.vertical, 4)
            HStack {
                Text("Turn off by itself").font(.system(size: 12.5))
                Spacer()
                if isOn, let until = model.keepAwakeOptions.until {
                    Text("Ends at \(until.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Picker("Turn off by itself", selection: binding(\.minutes)) {
                    ForEach(KeepAwakeOptions.durations, id: \.self) { minutes in
                        Text(minutes == nil ? "Never" : "After \(KeepAwakeOptions.label(minutes: minutes))").tag(minutes)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Toggle(isOn: binding(\.display)) {
                Text("Keep the display on too").font(.system(size: 12.5))
            }
            Toggle(isOn: binding(\.onlyOnPower)) {
                Text("Only while the Mac is plugged in").font(.system(size: 12.5))
            }
            Toggle(isOn: binding(\.onlyWhileWorking)) {
                Text("Only while an agent is working").font(.system(size: 12.5))
            }
            .help("An agent that waits for you, is done, or a shell, does not keep the Mac awake")
        }
        .toggleStyle(.checkbox)
    }
}

/// What AgentTerm reports to its developer, and the switches for it.
struct PrivacySettingsView: View {
    @StateObject private var preferences = TelemetryPreferences()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsHeader(
                symbol: "hand.raised.fill", tint: .blue, title: "Privacy",
                subtitle: "What \(AppChannel.current.appName) reports to its developer. Your terminals and prompts are never part of it.")
            SettingsCard {
                // Off in a build with no reporting service, whatever it
                // keeps (#212).
                let crash = DependentSwitch(stored: preferences.crashReports, stoppedBy: preferences.stoppedBy)
                Toggle(isOn: Binding(get: { crash.shown }, set: { preferences.crashReports = $0 })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(TelemetryPreferences.Wording.crashTitle).font(.system(size: 13, weight: .medium))
                        Text(TelemetryPreferences.Wording.questionDetail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!crash.isEnabled)
                .accessibilityLabel(TelemetryPreferences.Wording.crashTitle)
                .accessibilityIdentifier("privacy-crash")
            }
            SettingsCard {
                let usage = DependentSwitch(stored: preferences.usageStatistics, stoppedBy: preferences.stoppedBy)
                Toggle(isOn: Binding(get: { usage.shown }, set: { preferences.usageStatistics = $0 })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(TelemetryPreferences.Wording.usageTitle).font(.system(size: 13, weight: .medium))
                        Text(TelemetryPreferences.Wording.usageDetail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!usage.isEnabled)
                .accessibilityLabel(TelemetryPreferences.Wording.usageTitle)
                .accessibilityIdentifier("privacy-usage")
            }
            if let stoppedBy = preferences.stoppedBy {
                Label(stoppedBy, systemImage: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(maxWidth: 680, alignment: .top)
        .frame(maxWidth: .infinity)
    }
}

/// Title of a settings pane: a tinted tile, a name and a line about it.
struct SettingsHeader: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A rounded panel that groups related settings.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started with `swift run` instead of from an app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // With the window closed and the app living in the menu bar, the
        // Dock icon goes too, as it does for other menu bar apps.
        // swiftlint:disable:next discarded_notification_center_observer - for as long as the app runs
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            guard MenuBarMode.isOn, let closing = notification.object as? NSWindow, closing.canBecomeMain else { return }
            DispatchQueue.main.async {
                let open = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.canBecomeMain }
                if !open { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    /// Closing the window quits, unless the app is set to stay in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !MenuBarMode.isOn }

    /// Opened again from the Dock, Launchpad or the Finder: back to a
    /// normal app, with its window. SwiftUI does not open a `Window` scene
    /// again by itself once it was closed while the app stayed in the menu
    /// bar, so the app showed nothing (#182).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        if !flag { MainWindow.open?() }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
}

/// The way to open the main window again from outside SwiftUI's views (the
/// app's delegate), kept by the window when it is first shown.
@MainActor
enum MainWindow {
    static var open: (() -> Void)?
}

/// Keeps `MainWindow.open`: SwiftUI's action, which still opens the window
/// after it was closed.
private struct MainWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { MainWindow.open = { openWindow(id: "main") } }
    }
}

/// The tabs of the middle pane as menu items.
private struct TabCommands: View {
    @ObservedObject var model: AppModel
    /// What is in front, which its items follow (#178).
    @ObservedObject var front: FrontState

    private var names: [String] { model.visibleTabs.map(model.tabName) }

    var body: some View {
        // Command and a number shows the tab in that place.
        ForEach(Array(names.prefix(9).enumerated()), id: \.offset) { index, name in
            Button(name) { model.selectTab(number: index + 1) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        }
        if !names.isEmpty { Divider() }
        Button("Next Tab") { model.selectTab(offset: 1) }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(model.tabCount < 2)
        Button("Previous Tab") { model.selectTab(offset: -1) }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(model.tabCount < 2)
        Divider()
        let front = model.frontStripTab
        Button(front.map(model.tabLayout.isPinned) == true ? "Unpin Tab" : "Pin Tab") {
            if let front { model.setTabPinned(front, !model.tabLayout.isPinned(front)) }
        }
        .disabled(front == nil)
        Button("Move Tab Left") { if let front { model.moveTab(front, by: -1) } }
            .keyboardShortcut("[", modifiers: [.command, .control, .shift])
            .disabled(model.tabCount < 2)
        Button("Move Tab Right") { if let front { model.moveTab(front, by: 1) } }
            .keyboardShortcut("]", modifiers: [.command, .control, .shift])
            .disabled(model.tabCount < 2)
        Divider()
        Button("End Session") { model.closeFrontTab() }
            .keyboardShortcut("w")
            .disabled(model.selectedSession == nil)
        // What closes many tabs closes those of the pane the keyboard is
        // in (#69): the ones the user sees there.
        let pane = model.paneLayout.focused
        Button(model.asksToClose(.init(keepGroup: model.frontStripTab, pane: pane)) ? "Close Other Tabs…" : "Close Other Tabs") { model.closeTabs(.init(keepGroup: model.frontStripTab, pane: pane)) }
            .disabled(model.tabCount < 2)
        Button(model.asksToClose(.init(pane: pane)) ? "Close All Tabs…" : "Close All Tabs") { model.closeTabs(.init(pane: pane)) }
            .disabled(model.tabCount == 0)
    }
}

/// Moving about the group in front with the keyboard alone. In an agent's
/// tab, about its area (#69): the agent, its shells, and one of them shown
/// alone for a while. In the user's shells (#127): the one before, the one
/// after. The same keys for both: Option and Command with an arrow.
private struct GroupItemCommands: View {
    @ObservedObject var model: AppModel
    /// What is in front, which its items follow (#178).
    @ObservedObject var front: FrontState

    private var area: Bool { model.agentAreaInFront != nil }
    private var several: Bool { model.paneLayout.focusedPane.front.map { model.members(of: $0).count > 1 } ?? false }

    var body: some View {
        Divider()
        Button(area ? "Keyboard to the Agent" : "Previous Item in Group") {
            if area { model.moveKeyboard(to: .agent) } else { model.showNextMember(-1) }
        }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        .disabled(area ? !model.canMoveKeyboard(to: .agent) : !several)
        Button("Next Item in Group") { model.showNextMember(1) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(area || !several)
        Button("Keyboard to Its Shells") { model.moveKeyboard(to: .shells) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(!model.canMoveKeyboard(to: .shells))
        // An item of the row by its number, left to right (#171).
        ForEach(1...9, id: \.self) { number in
            Button("Item \(number) in Group") { model.showMember(number: number) }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [.command, .option])
                .disabled(model.frontMemberCount < number)
        }
        Toggle(
            "Show This Part Alone",
            isOn: Binding(get: { model.agentAreaInFront.flatMap { model.agentAreaAlone[$0] } != nil }, set: { _ in model.toggleAlone() })
        )
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        .disabled(!area)
        Divider()
    }
}

/// ⌘, : Settings, in the window, which is brought back if it was closed.
private struct SettingsCommand: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Settings…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            model.show(.settings, toggling: false)
        }
        .keyboardShortcut(",")
    }
}
