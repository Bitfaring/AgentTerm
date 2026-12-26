import AgentTermProtocol
import AppKit
import SwiftUI

/// The bar at the window's left edge: Sessions and Settings, the window's
/// places, as the iPhone's tabs are. The place shown hides
/// its list when pressed again.
struct ActivityBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 4) {
            item(.sessions, "Sessions", "terminal")
            Spacer(minLength: 0)
            item(.settings, "Settings", "gearshape")
        }
        .padding(.vertical, 8)
        .frame(width: 46)
        .frame(maxHeight: .infinity)
        .background(Theme.activityBar)
    }

    private func item(_ place: AppModel.Place, _ title: String, _ symbol: String) -> some View {
        ActivityBarItem(
            title: title, symbol: symbol, selected: model.place == place, listShown: model.showSidebar,
            shortcut: place == .settings ? " (⌘,)" : ""
        ) { model.show(place) }
        .accessibilityIdentifier("place-\(place.rawValue)")
    }
}

private struct ActivityBarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let listShown: Bool
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(selected ? Color.primary : (hovering ? Color.primary.opacity(0.85) : Color.secondary))
                .frame(width: 46, height: 40)
                .overlay(alignment: .leading) {
                    // Which place is shown, as VS Code marks it.
                    if selected { Rectangle().fill(Color.accentColor).frame(width: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(selected && listShown ? "Hide the list of \(title)" : title + shortcut)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Settings' panes, the one shown in the middle of the window.
struct SettingsSections: View {
    @EnvironmentObject private var model: AppModel

    static let panes: [(tag: String, title: String, symbol: String)] = [
        ("general", "General", "gearshape"), ("shell", "Shell", "terminal"), ("hooks", AgentLinkWords.title, "puzzlepiece.extension"),
        ("permissions", "Permissions", "lock.shield"), ("privacy", "Privacy", "hand.raised"),
    ]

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
