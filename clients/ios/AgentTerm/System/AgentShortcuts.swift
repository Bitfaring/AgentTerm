import AgentTermProtocol
import AppIntents

extension AgentErrand.Failure: @retroactive CustomLocalizedStringResourceConvertible {
    public var localizedStringResource: LocalizedStringResource { "\(words)" }
}

/// An agent on the Mac, for Siri and Shortcuts to name.
struct AgentEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Agent")
    static let defaultQuery = AgentEntityQuery()

    /// The Mac's own number of its session: it is another agent's after the
    /// Mac started its sessions anew, which `digest` tells apart when
    /// something is sent.
    let id: Int
    @Property(title: "Name") var name: String
    @Property(title: "Folder") var folder: String
    @Property(title: "Status") var status: String
    @Property(title: "Is Waiting") var isWaiting: Bool

    init(_ card: AgentCard) {
        id = Int(card.session)
        name = card.name
        folder = card.folder
        status = card.doing
        isWaiting = card.kind.isWaiting
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(folder), \(status)") }
}

struct AgentEntityQuery: EntityStringQuery {
    @MainActor private func all() async throws -> [AgentEntity] { try await PhoneModel.shared.agentsNow().map(AgentEntity.init) }

    func entities(for identifiers: [Int]) async throws -> [AgentEntity] { try await all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [AgentEntity] {
        try await all().filter { $0.name.localizedCaseInsensitiveContains(string) || $0.folder.localizedCaseInsensitiveContains(string) }
    }
    func suggestedEntities() async throws -> [AgentEntity] { try await all() }
}

struct WaitingAgentsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Waiting Agents"
    // periphery:ignore - read by the system
    static let description = IntentDescription("Says which agents wait for you.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[AgentEntity]> & ProvidesDialog {
        let cards = try await PhoneModel.shared.agentsNow()
        let words = AgentWords.waiting(cards, mac: PhoneModel.shared.current?.name ?? "your computer")
        return .result(value: cards.filter(\.kind.isWaiting).map(AgentEntity.init), dialog: "\(words)")
    }
}

struct SendToAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Send to Agent"
    // periphery:ignore - read by the system
    static let description = IntentDescription("Answers an agent, or gives one that is done its next instruction.")
    /// It runs something on the Mac: the iPhone is unlocked first, as for a
    /// reply to a notification.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @Parameter(title: "Agent", requestValueDialog: "Which agent?") var agent: AgentEntity
    @Parameter(title: "Message", requestValueDialog: "What should I send?") var message: String

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$message) to \(\.$agent)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !PhoneModel.shared.lock.isLocked else { throw AgentErrand.Failure.refused(LockWords.siri) }
        try await PhoneModel.shared.send(message, to: SessionID(truncatingIfNeeded: agent.id), named: agent.name)
        return .result(dialog: "Sent to \(agent.name).")
    }
}

struct OpenAgentIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Agent"
    // periphery:ignore - read by the system
    static let description = IntentDescription("Opens an agent's session.")

    @Parameter(title: "Agent", requestValueDialog: "Which agent?") var target: AgentEntity

    @MainActor func perform() async throws -> some IntentResult {
        guard let mac = PhoneModel.shared.current else { throw AgentErrand.Failure.notPaired }
        guard ProStore.shared.isPro else {
            ProStore.shared.offer(from: .outside)
            return .result()
        }
        PhoneModel.shared.open(session: SessionID(truncatingIfNeeded: target.id), onMac: mac.id)
        return .result()
    }
}

struct AgentTermShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WaitingAgentsIntent(),
            phrases: ["Which agents are waiting in \(.applicationName)", "What is waiting in \(.applicationName)", "Check my agents in \(.applicationName)"],
            shortTitle: "Waiting Agents", systemImageName: "exclamationmark.bubble.fill")
        AppShortcut(
            intent: SendToAgentIntent(), phrases: ["Send to an agent in \(.applicationName)", "Answer an agent in \(.applicationName)"], shortTitle: "Send to Agent",
            systemImageName: "arrow.up.message.fill")
        AppShortcut(
            intent: OpenWaitingAgentIntent(), phrases: ["Open the waiting agent in \(.applicationName)"], shortTitle: "Open Waiting Agent",
            systemImageName: "terminal.fill")
    }
}

/// Which notifications come during a Focus, chosen in the iPhone's Settings
/// for each Focus. iOS holds the others back itself, those that come through
/// Apple while the app is asleep too: each says what it is of
/// (`NoticeContent.Subject`).
struct AgentFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Agent Notifications"
    // periphery:ignore - read by the system
    static let description = IntentDescription("Choose which agents' notifications come during this Focus.")

    @Parameter(title: "Notify Me", default: .needed) var told: FocusNotices

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Agent Notifications", subtitle: "\(FocusNotices.caseDisplayRepresentations[told]?.title ?? "")") }

    var appContext: FocusFilterAppContext {
        FocusFilterAppContext(notificationFilterPredicate: NSPredicate(format: "SELF IN %@", told.subjects.map(\.rawValue)))
    }

    func perform() async throws -> some IntentResult { .result() }
}

enum FocusNotices: String, AppEnum {
    case all, needed

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Agent Notifications")
    static let caseDisplayRepresentations: [FocusNotices: DisplayRepresentation] = [
        .all: "About Everything", .needed: "Only When an Agent Needs Me",
    ]

    var subjects: [NoticeContent.Subject] { self == .all ? NoticeContent.Subject.allCases : [.waiting, .stopped] }
}
