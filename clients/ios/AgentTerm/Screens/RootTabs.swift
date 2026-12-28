import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI

/// The app's places inside a Mac, as the Mac's bar of places has them: its
/// sessions and the settings.
struct RootTabs: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        // Above every tab and every screen of one, as the Mac shows them
        // above every place, in room of their own (#328).
        VStack(spacing: 0) {
            TopBanners()
            tabs
        }
        .background(Palette.canvas.ignoresSafeArea())
    }

    private var tabs: some View {
        TabView(selection: $model.tab) {
            SessionsView()
                .tabItem { Label("Sessions", systemImage: "terminal") }
                .tag("sessions")
            SettingsTab()
                .readableWidth()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag("settings")
        }
        // On the tabs, not on one of them: what the Mac answers to
        // something asked in Settings has to be shown there too,
        // and an alert attached to a tab that is not in front does not
        // appear. For the same reason not on a list inside a tab, which
        // another screen, such as a terminal, may be on top of.
        .alert("AgentTerm", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

/// The app's settings, in the order of the Mac's Settings window: General,
/// Privacy, then what only a phone has, the Mac it is paired with. Those
/// the Mac keeps (keeping awake, starting at login) are the same there.
private struct SettingsTab: View {
    @EnvironmentObject private var model: PhoneModel
    @EnvironmentObject private var privacy: TelemetryPreferences
    @ObservedObject private var switches = PhoneModel.shared.switches
    @ObservedObject private var activity = PhoneModel.shared.liveActivity
    @State private var confirmingForget = false

    private var macName: String { model.pairing?.name ?? "the computer" }
    /// The Mac's own settings are changed only while it can be told: one
    /// changed while it cannot would be put back when it is reached again.
    private var online: Bool { model.status == .connected }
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
        NavigationStack {
            Form {
                // General, as on the Mac: keeping awake, and starting at login.
                Section {
                    Group {
                        if let keepAwake = model.keepAwake {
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
                        if let startAtLogin = model.startAtLogin {
                            Toggle("Start at Login", isOn: Binding(get: { startAtLogin }, set: { model.setStartAtLogin($0) }))
                                .accessibilityIdentifier("start-at-login")
                        }
                    }
                    .disabled(!online)
                } header: {
                    Text("General")
                } footer: {
                    Text(
                        (online ? "" : "Not connected to \(macName): these are as it last said, and can be changed once it is reached. ")
                            + (model.keepAwake == true ? model.keepAwakeOptions.until.map { "Awake until \($0.formatted(date: .omitted, time: .shortened)). " } ?? "" : "")
                            + "While a session is open \(macName) does not go to sleep by itself, so agents keep working and this \(ThisDevice.name) can still reach them. Closing its lid still puts it to sleep."
                            + (model.startAtLogin == nil ? "" : " With Start at Login, \(macName) can be reached after it restarts without AgentTerm being opened there first.")
                    )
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
                } header: {
                    Text("Agents")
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

                // As the Mac's Settings has them (#155).
                MacSettingsSection(macName: macName)

                // The phone's own: it listens and speaks.
                SpeechSection()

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
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(privacy.stoppedBy ?? TelemetryPreferences.Wording.usageDetail)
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

                ProSection()

                // About, last as on the Mac: the version and the two links.
                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text("\(AppVersion.label) · protocol \(agenttermProtocolVersion)").foregroundStyle(.secondary)
                    }
                    Link(destination: ProjectLinks.page) { Label("Project Page", systemImage: "globe") }
                    Link(destination: ProjectLinks.source) { Label("Source on GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
                } header: {
                    Text("About")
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
}

/// What the Mac says has stopped or cannot be done, above every tab as the
/// Mac shows it above every place, in room of its own: nothing of a tab is
/// hidden under it (#328), as it was when it floated over them.
private struct TopBanners: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        VStack(spacing: 8) {
            // What stopped, until it is dismissed on some device (#66).
            ForEach(model.failures) { failure in
                FailureBanner(failure: failure)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, model.failures.isEmpty ? 0 : 8)
    }
}

/// A part of AgentTerm on the Mac that stopped (#66: a top banner on both
/// apps, principle 3): what and why, in the words the Mac uses, until it
/// is dismissed on some device.
private struct FailureBanner: View {
    @EnvironmentObject private var model: PhoneModel
    let failure: PartFailure

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.headline(on: model.pairing?.name ?? "the computer"))
                    .font(.subheadline.weight(.semibold))
                    // Squeezed by other cards, the details give way first:
                    // the headline says what and where (#274).
                    .layoutPriority(1)
                Text(failure.details)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("failure-card")
            Spacer(minLength: 0)
            Button("Dismiss") { model.dismiss(failure) }
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("failure-dismiss")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.thinMaterial))
    }
}
