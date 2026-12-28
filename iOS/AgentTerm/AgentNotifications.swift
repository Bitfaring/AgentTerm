import AgentTermProtocol
import SwiftUI
import UserNotifications

/// Notifications of agents that finished or need an instruction (#22): the
/// app makes them itself, from what the host says over its connection,
/// while iOS lets the app run; after that, the Mac sends them through Apple
/// (#66) and the notification service extension makes the same ones.
final class AgentNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// Made as the app finishes launching (`AppDelegate`), as iOS asks of a
    /// notification center's delegate: the press that launched the app is
    /// told to it then, before the model is (#277).
    static let shared = AgentNotifications()

    weak var model: PhoneModel? {
        didSet {
            guard model != nil else { return }
            let waiting = untilTheModel
            untilTheModel = []
            for answer in waiting { answer() }
        }
    }
    /// What a notification's press asked before the model was made.
    private var untilTheModel: [() -> Void] = []

    /// Runs `answer` with the model there, at once or once it is.
    private func withModel(_ answer: @escaping () -> Void) {
        if model != nil { answer() } else { untilTheModel.append(answer) }
    }
    /// Whether iOS was asked, and who waits for its answer (#200).
    private var permission = PermissionAsk<(Bool) -> Void>()

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Added to what iOS keeps, never in its place: the categories the
        // extension made for notifications that came while the app was not
        // running hold their buttons (#277).
        center.getNotificationCategories { known in center.setNotificationCategories(known.union(NoticeContent.fixedCategories)) }
    }

    /// The categories of questions with choices (#55), by the notification
    /// each is for: iOS takes a notification's buttons from its category,
    /// so a question's choices make one of its own, replaced by the next
    /// thing told of the same session.
    private var choiceCategories: [String: UNNotificationCategory] = [:]

    /// The category of a notice: one of its own for a question with
    /// choices, a button for each and the text reply after them.
    private func category(of notice: AgentNotice, request: String) -> String {
        choiceCategories[request] = NoticeContent.choiceCategory(of: notice, request: request)
        if let own = choiceCategories[request] { return own.identifier }
        return notice.takesAReply ? NoticeContent.replyCategory : NoticeContent.openCategory
    }

    /// Asks iOS, the first time, whether the app may notify; `done` is told
    /// whether it may. Never while the app's notifications are off (#195):
    /// whatever asks, iOS is asked only once the user turns them on. What
    /// asks while iOS's question is open is told its answer (#200), not the
    /// settings, which say "not determined" until then.
    @MainActor func askOnce(_ done: ((Bool) -> Void)? = nil) {
        let done = done ?? { _ in }
        switch permission.ask(done, switchedOn: model?.switches.tellsOfAgents != false) {
        case .refuse:
            done(false)
        case .wait:
            break
        case .readSettings:
            UNUserNotificationCenter.current().getNotificationSettings { settings in done(settings.authorizationStatus == .authorized) }
        case .request:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                DispatchQueue.main.async {
                    for waiting in self.permission.answered() { waiting(granted) }
                }
            }
        }
    }

    /// Takes back what was posted of these notices: handled, here or on
    /// another device (#66).
    func remove(mac: String, notices: [UInt64]) {
        guard !notices.isEmpty else { return }
        let identifiers = notices.map { PushNotice.identifier(mac: mac, notice: $0) }
        for identifier in identifiers { choiceCategories[identifier] = nil }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    /// Takes back the notifications of a Mac's agents that are over, by the
    /// session each is of and the digest of what its agent said.
    func remove(mac: String, where isOver: @escaping (SessionID, String) -> Bool) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { shown in
            let over = shown.map(\.request).filter { request in
                let info = request.content.userInfo
                guard info["mac"] as? String == mac, let session = info["session"] as? Int, let digest = info["stateDigest"] as? String else { return false }
                return isOver(SessionID(truncatingIfNeeded: session), digest)
            }
            guard !over.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: over.map(\.identifier))
        }
    }

    @MainActor func post(_ notice: Notice, mac: String, macName: String) {
        askOnce()
        let identifier = PushNotice.identifier(mac: mac, notice: notice.id)
        let content: UNMutableNotificationContent
        if let agent = notice.agentNotice {
            content = NoticeContent.content(of: agent, id: notice.id, mac: mac, macName: macName)
            content.categoryIdentifier = category(of: agent, request: identifier)
        } else {
            content = NoticeContent.content(of: nil, id: notice.id, mac: mac, macName: macName, title: notice.title(on: macName), body: notice.body)
        }
        let center = UNUserNotificationCenter.current()
        let made = Set(choiceCategories.values)
        // Its category first, added to what iOS keeps, as the extension does
        // (#277): an earlier notification's buttons stay. Then, not again
        // what came through Apple while the app was asleep: the same name
        // replaces it, and one shown already is left as it is.
        center.getNotificationCategories { known in
            let kept = known.filter { old in !made.contains { $0.identifier == old.identifier } }
            center.setNotificationCategories(kept.union(made).union(NoticeContent.fixedCategories))
            center.getDeliveredNotifications { shown in
                guard !shown.contains(where: { $0.request.identifier == identifier }) else { return }
                center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            }
        }
    }

    /// A background push that takes a notification back (#66), until the
    /// extension can do it itself.
    static func takeBack(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let gone = userInfo["g"] as? String else { return false }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [gone])
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let info = content.userInfo
        let session = (info["session"] as? Int).map { SessionID(truncatingIfNeeded: $0) }
        // The whole state from a notification the app made; from a push
        // (#66), what names it.
        let state = (info["state"] as? String).flatMap { MessageCoding.decode(AgentState.self, from: Data($0.utf8)) }
        let digest = info["stateDigest"] as? String
        let action = response.actionIdentifier
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        let noticeID = (info["notice"] as? String).flatMap(UInt64.init)
        if action == UNNotificationDismissActionIdentifier {
            DispatchQueue.main.async { [weak self] in
                defer { completionHandler() }
                self?.withModel { [weak self] in
                    if let noticeID, let mac = info["mac"] as? String { self?.model?.dismissNotice(noticeID, onMac: mac) }
                }
            }
            return
        }
        // A button's title is the choice, in the agent's words: from the
        // state, else from the category the extension made for it.
        center.getNotificationCategories { categories in
            let button = categories.first { $0.identifier == content.categoryIdentifier }?.actions.first { $0.identifier == action }?.title
            DispatchQueue.main.async { [weak self] in
                defer { completionHandler() }
                // A press that launched the app waits for its model (#277).
                self?.withModel { [weak self] in
                    guard let model = self?.model, let mac = info["mac"] as? String else { return }
                    guard let session else {
                        // A failure: read once it is opened.
                        if let noticeID, action == UNNotificationDefaultActionIdentifier { model.dismissNotice(noticeID, onMac: mac) }
                        return
                    }
                    var text = typed
                    if text == nil, action.hasPrefix("choice-") {
                        text =
                            state.flatMap { AgentNotice(session: session, name: "", folder: "", state: $0).choice(ofButton: action) }
                            ?? (info[NoticeContent.choicesKey] as? [String: String])?[action] ?? button
                    }
                    if let text {
                        if let state, model.pairing?.id == mac {
                            model.answer(session: session, to: state, text: text)
                        } else if let digest {
                            model.answer(session: session, onMac: mac, digest: digest, text: text)
                        }
                    } else if action == UNNotificationDefaultActionIdentifier {
                        model.open(session: session, onMac: mac)
                    }
                }
            }
        }
    }

    /// In front too, iOS's own banner (#66, decided 2026-11-19): the app
    /// draws none. Not for the session on screen, which is then seen.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let session = (notification.request.content.userInfo["session"] as? Int).map { SessionID(truncatingIfNeeded: $0) }
        DispatchQueue.main.async { [weak self] in
            if let session, session == self?.model?.openSessionID {
                completionHandler([])
            } else {
                completionHandler([.banner, .list, .sound])
            }
        }
    }

}
