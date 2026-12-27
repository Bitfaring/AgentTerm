import AgentTermProtocol
import SwiftUI

struct WindowSheets: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.showPairing) {
                PairingView(port: model.hostPort)
            }
            .sheet(isPresented: $model.showPairMac) {
                PairMacSheet()
            }
            .sheet(isPresented: $model.showOnboarding) {
                OnboardingView()
            }
            .sheet(isPresented: $model.showBrowseFolders) {
                BrowseFoldersSheet()
            }
            .sheet(item: $model.installGuide) { guide in
                AgentInstallSheet(guide: guide)
            }
    }
}

struct WindowQuestions: ViewModifier {
    @EnvironmentObject private var model: AppModel

    private var closeQuestion: String {
        guard let request = model.pendingCloseRequest else { return "" }
        let count = model.sessionsEnded(by: request).count
        let kept = request.keepGroup != nil
        return "End \(count) \(count == 1 ? "session" : "sessions") and close \(kept ? "every other tab" : "every tab")?"
    }

    // The questions are worked out here rather than where they are asked:
    // inside the long chain of the window's sheets and dialogs each of them
    // is one more thing the compiler has to work out at once, and on a slow
    // machine it gives up.
    private var endQuestion: String { CloseWords.endQuestion(model.pendingEnd?.displayName ?? "this session") }

    /// An agent's shells end with it (#145).
    private var endMessage: String {
        let tab = model.pendingEnd.map(TabID.session) ?? ""
        return CloseWords.endMessage(shells: model.companions.shells[tab]?.count ?? 0)
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                endQuestion,
                isPresented: Binding(get: { model.pendingEnd != nil }, set: { if !$0 { model.pendingEnd = nil } }),
                titleVisibility: .visible, presenting: model.pendingEnd
            ) { session in
                Button(CloseWords.endButton, role: .destructive) { model.close(session.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(endMessage)
            }
            .confirmationDialog(
                closeQuestion,
                isPresented: Binding(get: { model.pendingCloseRequest != nil }, set: { if !$0 { model.pendingCloseRequest = nil } }),
                titleVisibility: .visible, presenting: model.pendingCloseRequest
            ) { request in
                Button("End Sessions and Close", role: .destructive) { model.closeTabsConfirmed(request) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("What is running in the terminals stops.")
            }
            .modifier(CloseGroupQuestion())
    }
}

/// Closing the user's Shells tab and all it holds is asked first (#145),
/// in the words both apps use.
private struct CloseGroupQuestion: ViewModifier {
    @EnvironmentObject private var model: AppModel

    private var count: Int { model.pendingGroupClose.map { model.members(of: $0).count } ?? 0 }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                CloseWords.shellsQuestion(count: count),
                isPresented: Binding(get: { model.pendingGroupClose != nil }, set: { if !$0 { model.pendingGroupClose = nil } }),
                titleVisibility: .visible, presenting: model.pendingGroupClose
            ) { group in
                Button(CloseWords.shellsButton(count: count), role: .destructive) { model.closeGroup(group) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(CloseWords.shellsMessage)
            }
    }
}

/// Offers the session in front to the iPhone, and takes the iPhone's.
struct WindowHandoff: ViewModifier {
    @EnvironmentObject private var model: AppModel
    // periphery:ignore - tells of another session in front, which `handoff` is of
    @EnvironmentObject private var front: FrontState

    func body(content: Content) -> some View {
        content
            .userActivity(SessionHandoff.activityType, element: model.handoff) { handoff, activity in
                activity.title = AppChannel.current.appName
                activity.userInfo = handoff.userInfo
            }
            .onContinueUserActivity(SessionHandoff.activityType) { activity in
                if let handoff = SessionHandoff(activity.userInfo) { model.open(handoff) }
            }
    }
}

struct WindowAlerts: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content
            .alert("AgentTerm", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.notice ?? "")
            }
    }
}
