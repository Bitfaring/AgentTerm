import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import SwiftUI

/// The phone's own settings, each part a screen of its own, and the computers
/// it is paired with. What is a computer's is changed in AgentTerm there.
struct SettingsTab: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject private var prompts = PhoneModel.shared.prompts
    @ObservedObject private var keyBar = PhoneModel.shared.keyBar
    @ObservedObject private var lock = PhoneModel.shared.lock

    var body: some View {
        NavigationStack {
            Form {
                Section("This \(ThisDevice.name)") {
                    row("Notifications", "bell", id: "notifications") { NotificationSettingsScreen() }
                    row(ShellWords.terminal, "textformat.size", id: "terminal") { TerminalSettingsScreen(looks: model.looks) }
                    row(KeyBarWords.title, "keyboard", id: "key-bar", value: KeyBarWords.count(keyBar.keys.count)) { KeyBarSettingsScreen(layout: keyBar) }
                    row(PromptWords.settings, "bookmark", id: "prompts", value: "\(prompts.saved.count)") { PromptsScreen(prompts: prompts, kind: .saved) }
                    if Dictation.isThere { row(DictationWords.settings, "mic", id: "dictation") { DictationSettingsScreen() } }
                    row(SpokenWords.settings, "speaker.wave.2", id: "read-aloud") { ReadAloudSettingsScreen() }
                    row(LockWords.title, "faceid", id: "app-lock", value: lock.isOn ? "On" : "Off") { AppLockSettingsScreen(lock: lock) }
                    row("Privacy", "hand.raised", id: "privacy") { PrivacySettingsScreen() }
                }
                Section {
                    ForEach(model.links) { link in
                        NavigationLink {
                            ComputerScreen(link: link)
                        } label: {
                            ComputerLabel(link: link)
                        }
                        .accessibilityIdentifier("settings-computer")
                    }
                    Button {
                        model.pairAnother()
                    } label: {
                        Label("Pair Another Computer…", systemImage: "plus")
                    }
                    .accessibilityIdentifier("pair-another")
                } header: {
                    Text("Computers")
                } footer: {
                    Text("A computer's own settings are changed in AgentTerm on that computer.")
                }
                Section {
                    LabeledContent("Version", value: "\(AppVersion.label) · protocol \(agenttermProtocolVersion)")
                    Link(destination: ProjectLinks.page) { Label("Project Page", systemImage: "globe") }
                    Link(destination: ProjectLinks.source) { Label("Source on GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func row<Screen: View>(_ title: String, _ symbol: String, id: String, value: String? = nil, @ViewBuilder screen: @escaping () -> Screen) -> some View {
        NavigationLink(destination: screen) {
            LabeledContent {
                if let value { Text(value) }
            } label: {
                Label(title, systemImage: symbol)
            }
        }
        .accessibilityIdentifier("settings-\(id)")
    }
}

private struct ComputerLabel: View {
    @ObservedObject var link: MacLink

    var body: some View {
        HStack(spacing: 12) {
            ReachedDot(isReached: link.status == .connected)
            Text(link.name).lineLimit(1)
            Spacer(minLength: 8)
            Text(link.reached).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Settings > Notifications: what the phone is told of the agents, by the app,
/// through Apple, and on the lock screen.
private struct NotificationSettingsScreen: View {
    @ObservedObject private var switches = PhoneModel.shared.switches
    @ObservedObject private var activity = PhoneModel.shared.liveActivity

    /// The Live Activity switch, as iOS lets it work (#212).
    private var liveActivity: DependentSwitch {
        DependentSwitch.liveActivity(stored: activity.isWanted, allowed: activity.isAllowed)
    }

    var body: some View {
        Form {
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
                        + "Nothing is told while someone is at the computer. What an agent said shows on the lock screen only if iOS shows previews there."
                        + (liveActivity.stoppedBy.map { " " + $0 } ?? "")
                )
            }
        }
        .navigationTitle("Notifications")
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
