import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

// The Mac's settings that its own app has and the iPhone did not (#155):
// Shell and Agent Hooks, in the words the Mac uses (principle 9).

/// What each agent has of AgentTerm's in its own configuration on the Mac,
/// with Install, Remove and Install for All, run by the host there.
struct AgentHooksScreen: View {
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
                Text(AgentSetupWords.notInstalled(on: model.pairing?.name)).foregroundStyle(.secondary)
            }
        } header: {
            Text(state.name)
        } footer: {
            if let note = state.note { Text(note) }
        }
        // No identifier of its own: a section's would be its buttons'.
    }
}

/// Settings > Shell: which program the Mac's shells are and what is run in
/// them first, which the Mac keeps, then how the terminals look, which is
/// this device's own and can be set with no Mac in reach.
struct ShellSettingsScreen: View {
    @EnvironmentObject private var model: PhoneModel
    @State private var program = ""
    @State private var startup = ""
    @State private var choosingOther = false

    private var settings: ShellSettings {
        let path = program.trimmingCharacters(in: .whitespaces)
        return ShellSettings(program: path.isEmpty ? nil : path, startup: startup)
    }
    private var changed: Bool { model.shellSettings.map { $0.settings != settings } ?? false }
    private var online: Bool { model.status == .connected }

    var body: some View {
        Form {
            if let shell = model.shellSettings {
                Section {
                    Picker("Program", selection: picked(among: shell)) {
                        Text(ShellWords.usual(shell.loginShell)).tag("")
                        ForEach(shell.shells.filter { $0 != shell.loginShell }, id: \.self) { path in Text(path).tag(path) }
                        if let program = shell.settings.program, program != shell.loginShell, !shell.shells.contains(program) { Text(program).tag(program) }
                        Text(ShellWords.other).tag(Self.other)
                    }
                    .accessibilityIdentifier("shell-program")
                    if choosingOther {
                        TextField("/path/to/shell", text: $program)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("shell-program-path")
                    }
                } footer: {
                    Text("The program of each new shell, there and from this \(ThisDevice.name). \(ShellWords.commands)")
                }
                .disabled(!online)
                Section {
                    TextField("None", text: $startup, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("shell-startup")
                } header: {
                    Text("Run in Your Shells")
                } footer: {
                    Text("Typed into each shell you open, with Return, once it shows its prompt.")
                }
                .disabled(!online)
            } else if online {
                ProgressView()
            }
            LooksSection(looks: model.looks)
        }
        .navigationTitle("Shell")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Save") {
                model.setShellSettings(settings)
                choosingOther = false
            }
            .disabled(!changed || !online)
            .accessibilityIdentifier("shell-save")
        }
        .onAppear(perform: read)
        .onChange(of: model.shellSettings) { _, _ in read() }
    }

    /// No path of a program.
    private static let other = "other"

    private func picked(among shell: PhoneModel.MacShellSettings) -> Binding<String> {
        Binding(
            get: { choosingOther ? Self.other : program },
            set: { choice in
                choosingOther = choice == Self.other
                program = choosingOther ? shell.settings.program ?? "" : choice
            })
    }

    private func read() {
        guard let shell = model.shellSettings else { return }
        program = shell.settings.program ?? ""
        startup = shell.settings.startup
    }
}

/// How the terminals look on this device, as the Mac has it for its own.
private struct LooksSection: View {
    @ObservedObject var looks: TerminalLooks
    @State private var fonts: [(name: String, shown: String)] = []

    var body: some View {
        Section {
            Picker(ShellWords.font, selection: Binding(get: { looks.fontName ?? "" }, set: { looks.setFont($0.isEmpty ? nil : $0) })) {
                Text(ShellWords.systemFont).tag("")
                ForEach(fonts, id: \.name) { font in Text(font.shown).tag(font.name) }
            }
            .accessibilityIdentifier("terminal-font")
            Stepper(value: Binding(get: { looks.fontSize }, set: { looks.changeFontSize(by: $0 - looks.fontSize) }), in: TerminalLooks.fontSizes) {
                LabeledContent(ShellWords.size, value: "\(Int(looks.fontSize)) pt")
            }
            .accessibilityIdentifier("terminal-font-size")
            // As it comes out, before a terminal is opened.
            Text(verbatim: "$ git status --short")
                .font(Font(TerminalStyle.font(size: looks.fontSize)))
                .foregroundStyle(Color(TerminalStyle.foreground))
                .accessibilityHidden(true)
            Picker(ShellWords.cursor, selection: Binding(get: { looks.cursor }, set: { looks.set(cursor: $0) })) {
                ForEach(TerminalCursor.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("terminal-cursor")
            Toggle(ShellWords.blinks, isOn: Binding(get: { looks.cursorBlinks }, set: { looks.set(blinks: $0) }))
                .accessibilityIdentifier("terminal-cursor-blinks")
            Picker(ShellWords.scrollsBack, selection: Binding(get: { looks.scrollbackLines }, set: { looks.set(scrollback: $0) })) {
                ForEach(TerminalLooks.scrollbackChoices, id: \.self) { lines in Text(ShellWords.lines(lines)).tag(lines) }
            }
            .accessibilityIdentifier("terminal-scrollback")
        } header: {
            Text(ShellWords.terminal)
        } footer: {
            Text("How the terminals look on this \(ThisDevice.name). A computer has its own.")
        }
        .onAppear { fonts = TerminalLooks.monospacedFonts }
    }
}
