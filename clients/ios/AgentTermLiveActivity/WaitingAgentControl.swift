import AgentTermProtocol
import AppIntents
import SwiftUI
import WidgetKit

/// A button for Control Center and the Lock Screen, which opens the agent
/// that waits.
@available(iOS 18.0, *)
struct WaitingAgentControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "WaitingAgent") {
            ControlWidgetButton(action: OpenWaitingAgentIntent()) {
                Label("Waiting Agent", systemImage: AgentCard.Kind.waitingSymbol)
            }
        }
        .displayName("Waiting Agent")
        .description("Opens the agent that waits for you.")
    }
}
