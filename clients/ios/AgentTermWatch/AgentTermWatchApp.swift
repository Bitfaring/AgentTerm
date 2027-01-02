import AgentTermProtocol
import SwiftUI

/// The agents on the Mac, on the wrist: which one waits, and its answer.
/// The iPhone does the talking to the Mac.
@main
struct AgentTermWatchApp: App {
    @StateObject private var model = WatchModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack { AgentsList() }
                .environmentObject(model)
                .tint(WatchPalette.tint)
                // As it opens, too: it may be active before it is looked at.
                .onAppear { model.refresh() }
                .onChange(of: scenePhase) { _, phase in if phase == .active { model.refresh() } }
        }
    }
}

enum WatchPalette {
    static let tint = Color(red: 0.45, green: 0.62, blue: 0.98)

    static func color(_ kind: AgentCard.Kind) -> Color {
        switch kind {
        case .permission, .asking: return .orange
        case .done: return .green
        case .working: return .blue
        case .stopped: return .red
        case .interrupted, .unknown: return .secondary
        }
    }
}
