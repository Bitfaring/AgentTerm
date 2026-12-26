import AgentTermProtocol
import SwiftUI

/// The Mac's settings that its own app has and the iPhone did not (#155):
/// Agent Hooks and Shell, each a screen of its own, in the words the Mac
/// uses (principle 9).
struct MacSettingsSection: View {
    @EnvironmentObject private var model: PhoneModel
    let macName: String

    var body: some View {
        Section {
            NavigationLink {
                AgentHooksScreen()
            } label: {
                Label(AgentLinkWords.title, systemImage: "puzzlepiece.extension")
            }
            .accessibilityIdentifier("settings-hooks")
            NavigationLink {
                ShellSettingsScreen()
            } label: {
                Label("Shell", systemImage: "terminal")
            }
            .accessibilityIdentifier("settings-shell")
        } header: {
            Text("Set Up \(macName)")
        } footer: {
            Text("What \(macName) does with its agents and its shells: changed there, for every device.")
        }
        .disabled(model.status != .connected)
    }
}

/// What each agent has of AgentTerm's in its own configuration on the Mac,
/// with Install, Remove and Install for All, run by the host there.
private struct AgentHooksScreen: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        Form {
            if let report = model.agentSetup {
                Section {
                    Text(AgentSetupWords.explanation).font(.footnote).foregroundStyle(.secondary)
                    // Above the agents, as on the Mac (#153).
                    if report.needsSetup {
                        Button(AgentSetupWords.installAll) { model.runAgentSetup(agent: nil) }
                            .disabled(!report.busy.isEmpty)
                            .accessibilityIdentifier("setup-all")
                    }
                }
                ForEach(report.agents) { state in
                    AgentSetupSection(state: state, busy: report.busy.contains(state.agent))
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Asking the agents…").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(AgentLinkWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.askAgentSetup() }
    }
}

private struct AgentSetupSection: View {
    @EnvironmentObject private var model: PhoneModel
    let state: AgentSetupState
    let busy: Bool

    private func part(_ title: String, _ has: Bool?) -> some View {
        Label(title, systemImage: has == true ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(has == true ? Palette.added : .secondary)
            .accessibilityLabel("\(title), \(has == true ? "added" : "not added")")
    }

    var body: some View {
        Section {
            if state.installed {
                part(AgentSetupWords.hooks, state.hooks)
                if state.statusLine != nil { part(AgentSetupWords.statusLine, state.statusLine) }
                if state.sharedServerOff != nil { part(AgentSetupWords.sharedServer(off: state.sharedServerOff), state.sharedServerOff) }
                if let problem = state.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.footnote)
                        .accessibilityIdentifier("setup-problem-\(state.agent)")
                }
                if busy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(AgentSetupWords.working).foregroundStyle(.secondary)
                    }
                } else {
                    Button(state.isSetUp ? "Install Again" : AgentSetupWords.install) { model.runAgentSetup(agent: state.agent) }
                        .accessibilityIdentifier("setup-install-\(state.agent)")
                    if state.hooks == true || state.oldServer == true || state.statusLine == true {
                        Button(AgentSetupWords.remove, role: .destructive) { model.runAgentSetup(agent: state.agent, remove: true) }
                            .accessibilityIdentifier("setup-remove-\(state.agent)")
                    }
                }
            } else {
                Text(AgentSetupWords.notInstalled).foregroundStyle(.secondary)
            }
        } header: {
            Text(state.name)
        } footer: {
            if let note = state.note { Text(note) }
        }
        // No identifier of its own: a section's would be its buttons'.
    }
}

/// How the Mac's shells start: the program, and what is run in them first. The terminal's looks are each device's.
private struct ShellSettingsScreen: View {
    @EnvironmentObject private var model: PhoneModel
    @State private var program = ""
    @State private var startup = ""

    private var settings: ShellSettings { ShellSettings(program: program.isEmpty ? nil : program, startup: startup) }
    private var changed: Bool { model.shellSettings.map { $0.settings != settings } ?? false }

    var body: some View {
        Form {
            if let shell = model.shellSettings {
                Section {
                    Picker("Program", selection: $program) {
                        Text("Login shell (\((shell.loginShell as NSString).lastPathComponent))").tag("")
                        ForEach(shell.shells.filter { $0 != shell.loginShell }, id: \.self) { path in Text(path).tag(path) }
                        if !program.isEmpty, !shell.shells.contains(program) { Text(program).tag(program) }
                    }
                    .accessibilityIdentifier("shell-program")
                } footer: {
                    Text("The program of each new shell, from the Mac and from this \(ThisDevice.name). A session that runs a command, an agent's, starts through the login shell all the same.")
                }
                Section {
                    TextField("None", text: $startup, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("shell-startup")
                } header: {
                    Text("Run in Your Shells")
                } footer: {
                    Text("Typed into each shell you open, with Return, once it shows its prompt.")
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Shell")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Save") { model.setShellSettings(settings) }
                .disabled(!changed)
                .accessibilityIdentifier("shell-save")
        }
        .onAppear(perform: read)
        .onChange(of: model.shellSettings) { _, _ in read() }
    }

    private func read() {
        guard let shell = model.shellSettings else { return }
        program = shell.settings.program ?? ""
        startup = shell.settings.startup
    }
}
