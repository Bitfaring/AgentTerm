import AgentTermProtocol
import SwiftUI

/// One paired computer: how it is reached, what it has, and forgetting it.
/// Its own settings are changed in AgentTerm there.
struct ComputerScreen: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var link: MacLink
    @State private var confirmingForget = false

    private var agents: String {
        guard link.agentsLoaded else { return "…" }
        let names = link.installedAgents.map(\.name)
        return names.isEmpty ? "None found" : names.joined(separator: ", ")
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Connection") {
                    HStack(spacing: 7) {
                        ReachedDot(isReached: link.status == .connected)
                        Text(link.reached)
                    }
                }
                .accessibilityIdentifier("computer-connection")
                if link.status == .connected {
                    LabeledContent("Sessions", value: "\(link.sessions.count)")
                    LabeledContent("Agents", value: agents)
                }
            } footer: {
                Text("\(link.name)'s own settings are changed in AgentTerm on that computer.")
            }
            if link.status == .connected, link.hostMatch != .same {
                VersionCard(link: link).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } else if link.status != .connected {
                StatusCard(link: link).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section {
                Button {
                    link.refreshAgents()
                } label: {
                    Label("Check Agents Again", systemImage: "arrow.clockwise")
                }
                .disabled(link.status != .connected)
                Button(role: .destructive) {
                    confirmingForget = true
                } label: {
                    Label("Forget This Computer", systemImage: "xmark.circle")
                }
                .accessibilityIdentifier("forget-computer")
            }
        }
        .navigationTitle(link.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Forget \(link.name)?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { model.forget(link) }
        } message: {
            Text("Sessions keep running on \(link.name). To connect again you pair with it once more.")
        }
    }
}
