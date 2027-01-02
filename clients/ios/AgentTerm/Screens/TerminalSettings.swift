import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Settings > Terminal: how the terminals look on this device. A computer
/// has its own.
struct TerminalSettingsScreen: View {
    @ObservedObject var looks: TerminalLooks
    @State private var fonts: [(name: String, shown: String)] = []

    var body: some View {
        Form { looksSection }
            .navigationTitle(ShellWords.terminal)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { fonts = TerminalLooks.monospacedFonts }
    }

    private var looksSection: some View {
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
        } footer: {
            Text("How the terminals look on this \(ThisDevice.name). A computer has its own.")
        }
    }
}
