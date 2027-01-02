import AgentTermProtocol
import Foundation
import UserNotifications

/// What a notification of an agent says and offers (#22, #55), the same
/// whether the app makes it or its extension makes it from a push (#66).
enum NoticeContent {
    static let replyCategory = "agent-reply"
    static let openCategory = "agent-open"

    /// What a notification is of, for the filter of a Focus.
    enum Subject: String, CaseIterable {
        /// An agent needs permission, or asks.
        case waiting
        case done
        /// The Mac's host, or a session's program, stopped.
        case stopped
    }

    /// What runs something on the computer: the phone is unlocked first, and
    /// with App Lock on the app is opened, which asks before it is sent.
    private static var acting: UNNotificationActionOptions { AppLockSwitch.isOn() ? [.authenticationRequired, .foreground] : [.authenticationRequired] }

    /// The same buttons, as App Lock has them now.
    static func remade(_ category: UNNotificationCategory) -> UNNotificationCategory {
        let actions = category.actions.map { action in
            action is UNTextInputNotificationAction ? reply : UNNotificationAction(identifier: action.identifier, title: action.title, options: acting)
        }
        return UNNotificationCategory(identifier: category.identifier, actions: actions, intentIdentifiers: category.intentIdentifiers, options: category.options)
    }

    static var reply: UNNotificationAction {
        UNTextInputNotificationAction(
            identifier: "reply", title: "Reply", options: acting, textInputButtonTitle: "Send", textInputPlaceholder: "Your answer")
    }

    /// Dismissed from Notification Center is told too (`customDismissAction`):
    /// handled on one device, handled on all (#66).
    static var fixedCategories: Set<UNNotificationCategory> {
        [
            UNNotificationCategory(
                identifier: replyCategory, actions: [reply], intentIdentifiers: [], options: [.hiddenPreviewsShowTitle, .customDismissAction]),
            UNNotificationCategory(identifier: openCategory, actions: [], intentIdentifiers: [], options: [.hiddenPreviewsShowTitle, .customDismissAction]),
        ]
    }

    /// Put the text reply first so it remains available when iOS displays
    /// only the first few actions. Keep the choices in the agent’s order.
    static func choiceCategory(of notice: AgentNotice, request: String) -> UNNotificationCategory? {
        let buttons = notice.buttons
        guard !buttons.isEmpty else { return nil }
        let options = acting
        let actions = buttons.map { UNNotificationAction(identifier: $0.id, title: $0.title, options: options) }
        return UNNotificationCategory(
            identifier: "agent-choices-\(request)", actions: (notice.takesAReply ? [reply] : []) + actions, intentIdentifiers: [], options: [.hiddenPreviewsShowTitle, .customDismissAction])
    }

    /// The content of a notice, with its category for a notice that has
    /// none of its own. `digest` names the whole state when `notice` holds a
    /// shortened one (from a push): a reply then waits until the Mac says
    /// the agent is still in it. `title` and `body` stand for a failure's.
    /// Where a notification keeps what its buttons say, by their ids.
    static let choicesKey = "choices"

    static func content(
        of notice: AgentNotice?, id: UInt64, mac: String, macName: String, digest: String? = nil, title: String? = nil, body: String? = nil
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.sound = .default
        // Every notice that is a notification needs the user (#233): shown
        // during a Focus too, as the push says to iOS before the extension
        // makes this from it.
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = mac
        var info: [String: Any] = ["mac": mac, "notice": String(id)]
        content.filterCriteria = (notice.map { $0.state.isWaiting ? Subject.waiting : .done } ?? .stopped).rawValue
        if let notice {
            content.title = "\(notice.name) \(notice.why)"
            content.subtitle = "\((notice.folder as NSString).lastPathComponent) on \(macName)"
            // What the agent said shows only where iOS shows previews: by
            // default not on the lock screen. A question's choices are its
            // buttons, not its last line, which iOS cuts off after a long
            // question (#55).
            content.body = notice.words ?? ""
            content.categoryIdentifier = notice.takesAReply ? replyCategory : openCategory
            info["session"] = Int(notice.session)
            // What each button says, with the notification itself: the app,
            // launched by a press, finds it there whatever categories iOS
            // keeps by then (#277).
            if !notice.buttons.isEmpty { info[choicesKey] = Dictionary(notice.buttons.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }) }
            info["stateDigest"] = digest ?? PushNotice.digest(notice.state)
            if digest == nil { info["state"] = String(decoding: MessageCoding.encode(notice.state), as: UTF8.self) }
        } else {
            content.title = title ?? ""
            content.subtitle = macName
            content.body = body ?? ""
            content.categoryIdentifier = openCategory
        }
        content.userInfo = info
        return content
    }
}
