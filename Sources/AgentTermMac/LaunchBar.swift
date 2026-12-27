import AgentTermProtocol
import SwiftUI

/// Quick launch buttons for every agent AgentTerm knows, plus a plain
/// shell. One that is not installed on the Mac is there all the same,
/// dimmed, and says how to install it (#50): here only, as the owner
/// decided; everywhere else lists the agents that are installed.
struct LaunchBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(model.agents) { agent in
                if agent.isInstalled {
                    LaunchButton(title: agent.name, id: agent.id) { model.launch(agent) }
                        .help("Start \(agent.name) in \(model.workingDirectory)")
                } else {
                    LaunchButton(title: agent.name, id: agent.id, notInstalled: true) { model.showInstallGuide(for: agent) }
                        .help(AgentInstallGuide.forAgent(agent.id, name: agent.name)?.help(on: model.macName) ?? "\(agent.name) is not installed.")
                }
            }
            LaunchButton(title: "Shell", id: "shell") { model.launch(nil) }
                .help("Start a shell in \(model.workingDirectory)")
        }
        .disabled(model.status != .connected)
    }
}

/// Opens the pairing sheet. Filled, so it is the one button of the toolbar
/// that catches the eye.
struct PairButton: View {
    @EnvironmentObject private var model: AppModel
    @State private var hovering = false

    private static let tint = Color(red: 0.33, green: 0.52, blue: 0.96)

    var body: some View {
        Button {
            model.showPairing = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "qrcode").font(.system(size: 11, weight: .bold))
                Text("Pair Device").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Self.tint.opacity(hovering ? 1 : 0.88))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Pair an iPhone or another Mac to use this Mac's sessions from it")
        .accessibilityLabel("Pair Device")
    }
}

struct LaunchButton: View {
    let title: String
    let id: String
    var large = false
    /// An agent that is not installed: dimmed, with a mark that says so.
    var notInstalled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: large ? 8 : 6) {
                Image(systemName: Theme.symbol(for: id))
                    .font(.system(size: large ? 13 : 11, weight: .semibold))
                    .foregroundStyle(Theme.accent(for: id))
                if notInstalled {
                    // Its symbol and a mark, not its name: the header has
                    // room for the names of the agents that are installed,
                    // and its help and its label say which it is.
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: large ? 12 : 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    // In the middle of an empty folder, whole and on one line (#223).
                    Text(title)
                        .font(.system(size: large ? 13 : 12, weight: .medium))
                        .lineLimit(large ? 1 : nil)
                        .fixedSize(horizontal: large, vertical: false)
                }
            }
            .opacity(notInstalled ? 0.6 : 1)
            .padding(.horizontal, large ? 14 : 10)
            .padding(.vertical, large ? 9 : 5)
            .background(
                RoundedRectangle(cornerRadius: large ? 9 : 7, style: .continuous)
                    .fill(hovering ? Color.white.opacity(0.12) : Theme.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: large ? 9 : 7, style: .continuous)
                    .strokeBorder(Theme.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(notInstalled ? "\(title), not installed" : title)
        .accessibilityIdentifier("launch-\(id)")
    }
}
