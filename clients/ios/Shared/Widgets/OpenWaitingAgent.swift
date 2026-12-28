import AppIntents

/// Opens the app on the agent that waits for the user, or on the list when
/// none does: the button of Control Center, the Lock Screen and the Action
/// button. Both the app and its widget extension have it; it is done in the
/// app, which sets `inTheApp` as it starts.
struct OpenWaitingAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Waiting Agent"
    // periphery:ignore - read by the system
    static let description = IntentDescription("Opens AgentTerm on the agent that waits for you, or on the list of sessions when none does.")
    static let openAppWhenRun = true

    @MainActor static var inTheApp: (() async -> Void)?

    @MainActor func perform() async throws -> some IntentResult {
        await Self.inTheApp?()
        return .result()
    }
}
