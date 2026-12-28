import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// The app's settings: a list of its parts, each a screen of its own, in the
/// order and by the names of the Mac's list (Permissions are the Mac's
/// alone), then what only a phone has, the Mac it is paired with.
struct SettingsTab: View {
    @EnvironmentObject private var model: PhoneModel
    @State private var confirmingForget = false

    private var macName: String { model.pairing?.name ?? "the computer" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("General", "gearshape", id: "general") { GeneralSettingsScreen() }
                    row("Shell", "terminal", id: "shell") { ShellSettingsScreen() }
                    if Dictation.isThere { row(DictationWords.settings, "mic", id: "dictation") { DictationSettingsScreen() } }
                    row(SpokenWords.settings, "speaker.wave.2", id: "read-aloud") { ReadAloudSettingsScreen() }
                    row(AgentLinkWords.title, "puzzlepiece.extension", id: "hooks") { AgentHooksScreen() }
                        // Asked of the Mac as it is opened.
                        .disabled(model.status != .connected)
                    row("Privacy", "hand.raised", id: "privacy") { PrivacySettingsScreen() }
                } footer: {
                    if model.status != .connected { Text("Not connected to \(macName): \(AgentLinkWords.title) can be opened once it is reached.") }
                }

                // What only the phone has: the Mac it is looking at.
                Section {
                    Button {
                        model.showMacs()
                    } label: {
                        Label("Switch to Another Computer", systemImage: "arrow.left.arrow.right")
                    }
                    Button {
                        model.refreshAgents()
                    } label: {
                        Label("Check Agents Again", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.status != .connected)
                    Button(role: .destructive) {
                        confirmingForget = true
                    } label: {
                        Label("Forget This Computer", systemImage: "xmark.circle")
                    }
                } header: {
                    Text(macName)
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Forget this computer?", isPresented: $confirmingForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { model.forgetMac() }
            } message: {
                Text("Sessions keep running on \(macName). To connect again you pair with it once more.")
            }
        }
    }

    private func row<Screen: View>(_ title: String, _ symbol: String, id: String, @ViewBuilder screen: @escaping () -> Screen) -> some View {
        NavigationLink(destination: screen) { Label(title, systemImage: symbol) }
            .accessibilityIdentifier("settings-\(id)")
    }
}

/// Settings > General, its groups in the order of the Mac's cards: starting
/// at login, what is told, keeping awake, the version. Those the Mac keeps
/// (starting at login, keeping awake) are the same there.
private struct GeneralSettingsScreen: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject private var switches = PhoneModel.shared.switches
    @ObservedObject private var activity = PhoneModel.shared.liveActivity

    private var macName: String { model.pairing?.name ?? "the computer" }
    /// The Mac's own settings are changed only while it can be told: one
    /// changed while it cannot would be put back when it is reached again.
    private var online: Bool { model.status == .connected }
    /// Said under each group that cannot be changed now.
    private var outOfReach: String { online ? "" : "Not connected to \(macName): this is as it last said, and can be changed once it is reached. " }
    /// The Live Activity switch, as iOS lets it work (#212).
    private var liveActivity: DependentSwitch {
        DependentSwitch.liveActivity(stored: activity.isWanted, allowed: activity.isAllowed)
    }

    /// One of the keep awake options, changed on the Mac as it is changed here.
    private func option<Value>(_ keyPath: WritableKeyPath<KeepAwakeOptions, Value>) -> Binding<Value> {
        Binding(
            get: { model.keepAwakeOptions[keyPath: keyPath] },
            set: {
                var options = model.keepAwakeOptions
                options[keyPath: keyPath] = $0
                model.setKeepAwakeOptions(options)
            })
    }

    var body: some View {
        Form {
            if let startAtLogin = model.startAtLogin {
                Section {
                    Toggle("Start at Login", isOn: Binding(get: { startAtLogin }, set: { model.setStartAtLogin($0) }))
                        .disabled(!online)
                        .accessibilityIdentifier("start-at-login")
                } footer: {
                    Text(outOfReach + "With Start at Login, \(macName) can be reached after it restarts without AgentTerm being opened there first.")
                }
            }

            Section {
                Toggle("Tell me when an agent is done or needs me", isOn: $switches.tellsOfAgents)
                    .accessibilityIdentifier("notify-agents")
                // Through Apple while the app is closed (#66): off while
                // the one above is, whatever it keeps (#211), in a
                // build with no push (#212), and while iOS has
                // notifications off for the app (#213).
                let pushAlso = DependentSwitch.pushAlso(
                    stored: switches.alsoWhileClosed, notifications: switches.tellsOfAgents, channel: AppChannel.current, allowed: switches.isAllowed)
                Toggle(PushWords.toggle, isOn: Binding(get: { pushAlso.shown }, set: { switches.alsoWhileClosed = $0 }))
                    .disabled(!pushAlso.isEnabled)
                    .accessibilityIdentifier("push-also")
                // Off while iOS has Live Activities off for the app (#212).
                Toggle(AgentsStatus.toggle, isOn: Binding(get: { liveActivity.shown }, set: { activity.isWanted = $0 }))
                    .disabled(!liveActivity.isEnabled)
                    .accessibilityIdentifier("live-activity")
            } footer: {
                Text(
                    "While you work from this \(ThisDevice.name): a banner in the app, and a notification just after you leave it. "
                        + (switches.state == .on
                            ? PushWords.on + " "
                            : "Once iOS puts the app to sleep, after a short while, nothing arrives until you open it again. "
                                + (switches.state?.footnote.map { $0 + " " } ?? ""))
                        + "Nothing is told while someone is at \(macName). What an agent said shows on the lock screen only if iOS shows previews there."
                        + (liveActivity.stoppedBy.map { " " + $0 } ?? "")
                )
            }

            if let keepAwake = model.keepAwake {
                Section {
                    Group {
                        Toggle("Keep Computer Awake", isOn: Binding(get: { keepAwake }, set: { model.setKeepAwake($0) }))
                            .accessibilityIdentifier("keep-awake")
                        Picker("Turn off by itself", selection: option(\.minutes)) {
                            ForEach(KeepAwakeOptions.durations, id: \.self) { minutes in
                                Text(minutes == nil ? "Never" : "After \(KeepAwakeOptions.label(minutes: minutes))").tag(minutes)
                            }
                        }
                        Toggle("Keep the display on too", isOn: option(\.display))
                        Toggle("Only while plugged in", isOn: option(\.onlyOnPower))
                        Toggle("Only while an agent is working", isOn: option(\.onlyWhileWorking))
                    }
                    .disabled(!online)
                } footer: {
                    Text(
                        outOfReach
                            + (keepAwake ? model.keepAwakeOptions.until.map { "Awake until \($0.formatted(date: .omitted, time: .shortened)). " } ?? "" : "")
                            + "While a session is open \(macName) does not go to sleep by itself, so agents keep working and this \(ThisDevice.name) can still reach them. Closing its lid still puts it to sleep."
                    )
                }
            }

            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text("\(AppVersion.label) · protocol \(agenttermProtocolVersion)").foregroundStyle(.secondary)
                }
                Link(destination: ProjectLinks.page) { Label("Project Page", systemImage: "globe") }
                Link(destination: ProjectLinks.source) { Label("Source on GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings > Privacy: what may be sent to the developer.
private struct PrivacySettingsScreen: View {
    @EnvironmentObject private var privacy: TelemetryPreferences

    var body: some View {
        Form {
            Section {
                // Off in a build with no reporting service, whatever they
                // keep (#212).
                let crash = DependentSwitch(stored: privacy.crashReports, stoppedBy: privacy.stoppedBy)
                let usage = DependentSwitch(stored: privacy.usageStatistics, stoppedBy: privacy.stoppedBy)
                Toggle(TelemetryPreferences.Wording.crashTitle, isOn: Binding(get: { crash.shown }, set: { privacy.crashReports = $0 }))
                    .disabled(!crash.isEnabled)
                    .accessibilityIdentifier("privacy-crash")
                Toggle(TelemetryPreferences.Wording.usageTitle, isOn: Binding(get: { usage.shown }, set: { privacy.usageStatistics = $0 }))
                    .disabled(!usage.isEnabled)
                    .accessibilityIdentifier("privacy-usage")
            } footer: {
                Text(privacy.stoppedBy ?? TelemetryPreferences.Wording.usageDetail)
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
