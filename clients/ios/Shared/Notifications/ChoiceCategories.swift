import AgentTermProtocol
import UserNotifications

/// The categories of questions with choices (#55), by the notification each
/// is for: iOS takes a notification's buttons from its category, so a
/// question's choices make one of its own. Kept until the notification is
/// gone, however it went (#376).
struct ChoiceCategories {
    private var made: [String: UNNotificationCategory] = [:]

    var all: Set<UNNotificationCategory> { Set(made.values) }

    /// The category of a notice: one of its own for a question with choices,
    /// a button for each and the text reply after them.
    mutating func category(of notice: AgentNotice, request: String) -> String {
        made[request] = NoticeContent.choiceCategory(of: notice, request: request)
        if let own = made[request] { return own.identifier }
        return notice.takesAReply ? NoticeContent.replyCategory : NoticeContent.openCategory
    }

    mutating func forget(_ requests: [String]) {
        for request in requests { made[request] = nil }
    }
}
