import AgentTermKit
import Observation
import UIKit
import UserNotifications

/// Tells the user what the computer's plugins have to say once they have left the app, for as long
/// as iOS lets it run, and lets them answer right there.
@MainActor
@Observable
final class Notices: NSObject {
    static let shared = Notices()
    /// More of them iOS does not show.
    private static let mostButtons = 4
    private static let answerPrefix = "answer/"
    private static let textAction = "text"
    /// How long an answer waits for the computer.
    private static let patience = 100

    /// What iOS says; nil until it was asked.
    private(set) var isAllowed: Bool?
    private(set) var isUndecided = false

    /// What was told already: not again when the user swiped it away.
    @ObservationIgnored private var told: [String: Double] = [:]
    private var center: UNUserNotificationCenter { .current() }

    func start() {
        center.delegate = self
        check()
    }

    /// The user may have been in the system's settings.
    func came() {
        center.removeAllDeliveredNotifications()
        check()
    }

    private func check() {
        Task {
            let status = await center.notificationSettings().authorizationStatus
            isUndecided = status == .notDetermined
            isAllowed = status == .authorized || status == .provisional
        }
    }

    /// False when it was refused before: then only the system's settings help.
    func ask() async -> Bool {
        let isGiven = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        (isAllowed, isUndecided) = (isGiven, false)
        return isGiven
    }

    func follow(_ state: CoreState) {
        let model = PhoneModel.shared
        if UIApplication.shared.applicationState != .background {
            // They are on the screen.
            told = Dictionary(state.notices.map { ($0.id, $0.since) }) { _, last in last }
            return
        }
        guard state.isConnected else { return }
        let gone = told.keys.filter { id in !state.notices.contains { $0.id == id } }
        center.removeDeliveredNotifications(withIdentifiers: gone)
        gone.forEach { told[$0] = nil }
        guard model.preferences.wantsNotices, isAllowed == true else { return }
        for notice in state.notices where told[notice.id] != notice.since {
            told[notice.id] = notice.since
            tell(notice, of: state.session(notice.session), among: state.notices)
        }
    }

    private func tell(_ notice: Notice, of session: Session?, among all: [Notice]) {
        // Each has its own buttons, so each has a category of its own.
        center.setNotificationCategories(Set(all.map(category)))
        let content = UNMutableNotificationContent()
        content.title = [notice.title, session.map { Folders.name($0.cwd) }].compactMap(\.self).joined(separator: " · ")
        content.body = notice.text
        content.sound = .default
        content.categoryIdentifier = Self.name(of: notice)
        content.userInfo = ["notice": notice.id, "session": notice.session.map(Int.init) ?? -1]
        center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)) { error in
            if let error { NSLog("AgentTerm: a notification was refused: \(error)") }
        }
    }

    /// A new question's buttons never do what an old one's did.
    private static func name(of notice: Notice) -> String { "\(notice.id)/\(notice.since)" }

    /// All of its buttons or none: with some left out it would seem that there are no others.
    /// Whoever finds the phone locked gives no leave.
    private func category(_ notice: Notice) -> UNNotificationCategory {
        let isShort = notice.buttons.count + (notice.input == nil ? 0 : 1) <= Self.mostButtons
        var actions = (isShort ? notice.buttons : []).map {
            UNNotificationAction(identifier: Self.answerPrefix + $0.action, title: $0.title, options: .authenticationRequired)
        }
        if let input = notice.input {
            actions.append(
                UNTextInputNotificationAction(
                    identifier: Self.textAction, title: input, options: .authenticationRequired,
                    textInputButtonTitle: Words.send, textInputPlaceholder: input))
        }
        return UNNotificationCategory(
            identifier: Self.name(of: notice), actions: actions, intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: Words.notices)
    }

    private func heard(_ action: String, _ text: String?, notice: String, session: Int) async {
        let model = PhoneModel.shared
        if action == UNNotificationDefaultActionIdentifier {
            if let session = SessionID(exactly: session) { model.open(session) }
            return
        }
        let answer = action.hasPrefix(Self.answerPrefix) ? String(action.dropFirst(Self.answerPrefix.count)) : nil
        let written = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard answer != nil || written?.isEmpty == false else { return }
        // iOS has woken the app for it, and the connection has yet to come back.
        for _ in 0..<Self.patience where !model.state.isConnected { try? await Task.sleep(for: .milliseconds(100)) }
        guard model.state.isConnected else { return notSent(notice, session) }
        model.answer(notice, action: answer, text: written)
        // What was written is on its way before iOS pauses the app again.
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// In place of the buttons, which would do nothing now.
    private func notSent(_ notice: String, _ session: Int) {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (Words.notSent, Words.notSentReason)
        content.userInfo = ["notice": notice, "session": session]
        center.add(UNNotificationRequest(identifier: notice, content: content, trigger: nil))
    }
}

extension Notices: UNUserNotificationCenterDelegate {
    // Not the `async` one: iOS is then told from another thread that it is done, and stops the app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let (notice, session) = (info["notice"] as? String, info["session"] as? Int ?? -1)
        let (action, text) = (response.actionIdentifier, (response as? UNTextInputNotificationResponse)?.userText)
        nonisolated(unsafe) let done = done
        Task { @MainActor in
            if let notice { await heard(action, text, notice: notice, session: session) }
            done()
        }
    }
}
