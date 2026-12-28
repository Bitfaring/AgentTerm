import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Settings' panes, the one shown in the middle of the window.
struct SettingsSections: View {
    @EnvironmentObject private var model: AppModel

    static let panes: [(tag: String, title: String, symbol: String)] = [
        ("general", "General", "gearshape"), ("shell", "Shell", "terminal"),
        ("dictation", DictationWords.settings, "mic"), ("read-aloud", SpokenWords.settings, "speaker.wave.2"),
        ("hooks", AgentLinkWords.title, "puzzlepiece.extension"),
        ("permissions", "Permissions", "lock.shield"), ("privacy", "Privacy", "hand.raised"),
    ].filter { $0.tag != "dictation" || Dictation.isThere }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarTitle("SETTINGS")
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Self.panes, id: \.tag) { pane in
                    SettingsSectionRow(title: pane.title, symbol: pane.symbol, selected: model.settingsTab == pane.tag) {
                        model.settingsTab = pane.tag
                    }
                    .accessibilityIdentifier("settings-\(pane.tag)")
                }
            }
            .padding(.horizontal, 8)
            Spacer(minLength: 0)
        }
        .background(Theme.panel)
    }
}

private struct SettingsSectionRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Color.white.opacity(0.11) : (hovering ? Color.white.opacity(0.05) : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The pane of Settings chosen in its list, in the middle of the window.
struct SettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.settingsTab {
            case "hooks": ScrollView { AgentHooksSettingsView() }
            case "shell": ScrollView { ShellSettingsView() }
            case "dictation": ScrollView { DictationSettingsView() }
            case "read-aloud": ScrollView { ReadAloudSettingsView() }
            case "permissions": ScrollView { PermissionsView() }
            case "privacy": ScrollView { PrivacySettingsView() }
            default: SettingsView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
    }
}

/// The small capitals at the top of a list in the sidebar.
struct SidebarTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack {
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}
