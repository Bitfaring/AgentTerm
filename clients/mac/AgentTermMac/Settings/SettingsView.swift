import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI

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
    /// The computer these settings are of: this Mac, or the one on screen.
    private var computer: String { model.remote?.name ?? "the Mac" }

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
                                detail: "Your iPhone reaches \(computer) after a restart, without the app opened.",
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
                            "Keep \(computer) awake while sessions are running", id: "keep-awake",
                            detail: "So agents keep working and your iPhone can reach them.",
                            help: "Closing the lid still puts \(computer) to sleep. With no session open it sleeps as usual.",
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
                Text("Only while \(model.remote?.name ?? "the Mac") is plugged in").font(.system(size: 12.5))
            }
            Toggle(isOn: binding(\.onlyWhileWorking)) {
                Text("Only while an agent is working").font(.system(size: 12.5))
            }
            .help("An agent that waits for you, is done, or a shell, does not keep it awake")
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
