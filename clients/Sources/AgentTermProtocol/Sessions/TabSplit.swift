import Foundation

/// The parts of a project's place in the Mac's window: the tab on the left,
/// one on the right and one below the two, the last two turned on and off
/// from the end of the strip of tabs.
public enum SplitPart: String, Codable, Hashable, Sendable {
    case main, right, below
}

/// Which of a project's tabs are on show, where, and which has the keyboard.
/// Every agent and every shell is a tab of its own, at one level, and any of
/// them can be in any part (the owner's decision, 2026-12-27). The Mac app
/// keeps one for each project; the iPhone shows one tab at a time.
///
/// Every answer takes the project's tabs (`members`, in the strip's order).
/// A tab is never shown in two parts.
public struct TabSplit: Codable, Equatable, Sendable {
    /// The tab picked for the left, by its id.
    public private(set) var main: String?
    public private(set) var right: String?
    public private(set) var below: String?
    /// The part the keyboard was put in last; `focusedPart` says the one it
    /// is in, when that one is off since.
    private var focus = SplitPart.main
    /// The left's share of the width, beside the right.
    public private(set) var across = 0.5
    /// The share of the height above the one below.
    public private(set) var down = 0.62
    /// Parts turned on while no tab was left to show: each waits for the
    /// shell launched for it, in the order they were turned on. Not kept
    /// when the app quits: the launch is over then.
    public private(set) var waits: [Wait] = []

    private enum CodingKeys: String, CodingKey { case main, right, below, focus, across, down }

    /// A part waiting for the shell launched for it (#189), known by the
    /// number the launch was asked with (`CreateRequest.requestID`), which
    /// the host gives back with the session it made (`attached`) or with
    /// its refusal (`error`). A session started elsewhere meanwhile (File >
    /// New Shell, the iPhone) is never the one it waits for.
    public struct Wait: Equatable, Sendable {
        public let part: SplitPart
        public let request: Int
        /// The shell made for it, by its tab id, once the host said which.
        public fileprivate(set) var shell: String?
    }

    /// What turning a part on did.
    public enum TurnedOn: Equatable, Sendable {
        /// It shows a tab that was not on show.
        case shown(String)
        /// None was left: it waits for the shell the caller launches with
        /// the request number it gave.
        case waiting
    }

    public init(main: String? = nil, right: String? = nil, below: String? = nil) {
        self.main = main
        self.right = right
        self.below = below
    }

    // MARK: What is on show

    /// The parts that show a tab: the left, and the right and the one below
    /// while they are turned on with a tab still there.
    public func parts(in members: [String]) -> [SplitPart] {
        var parts: [SplitPart] = [.main]
        if let right, members.contains(right) { parts.append(.right) }
        if let below, members.contains(below) { parts.append(.below) }
        return parts
    }

    /// The tab a part shows. The left's is the one picked, else the first
    /// not shown in another part: never one the right or below shows, even
    /// when none is left for it (#188).
    public func tab(in part: SplitPart, members: [String]) -> String? {
        switch part {
        case .right: return right.flatMap { members.contains($0) ? $0 : nil }
        case .below: return below.flatMap { members.contains($0) ? $0 : nil }
        case .main:
            let others = [tab(in: .right, members: members), tab(in: .below, members: members)]
            if let main, members.contains(main), !others.contains(main) { return main }
            return members.first { !others.contains($0) }
        }
    }

    /// The tabs on show, as the strip marks them.
    public func onShow(members: [String]) -> Set<String> {
        Set(parts(in: members).compactMap { tab(in: $0, members: members) })
    }

    /// The part a tab is shown in; nil when it is not on show.
    public func part(showing item: String, members: [String]) -> SplitPart? {
        parts(in: members).first { tab(in: $0, members: members) == item }
    }

    /// The part the keyboard is in.
    public func focusedPart(members: [String]) -> SplitPart { parts(in: members).contains(focus) ? focus : .main }

    /// The tab the keyboard is in: the one in front.
    public func focusedTab(members: [String]) -> String? { tab(in: focusedPart(members: members), members: members) }

    // MARK: Changing it

    /// Puts the keyboard in a part.
    public mutating func focus(_ part: SplitPart) { focus = part }

    /// Puts a tab in front: the part that waits for it takes it (#189);
    /// already on show, its part has the keyboard; else the part that has
    /// the keyboard shows it.
    public mutating func place(_ item: String, members: [String]) {
        if takeNew(item, members: members) != nil { return }
        if let part = part(showing: item, members: members) {
            focus = part
            if part == .main { main = item }
            return
        }
        focus = focusedPart(members: members)
        set(focus, item)
    }

    /// Shows a tab in a part, the part turned on if it was off, with the
    /// keyboard. One shown in another part changes places with what the part
    /// showed; when that part was off (#188), the left it leaves takes the
    /// first tab not on show, and the right or below it leaves is turned
    /// off. False when it is refused, nothing changed: the left's tab, with
    /// none free to take its place (`TabSplitWords.leftKeepsIt`).
    public mutating func show(_ item: String, in part: SplitPart, members: [String]) -> Bool {
        guard members.contains(item) else { return false }
        let before = tab(in: part, members: members)
        if let from = self.part(showing: item, members: members), from != part {
            if let before {
                set(from, before)
            } else if from == .main {
                let shown = onShow(members: members)
                guard let free = members.first(where: { !shown.contains($0) }) else { return false }
                main = free
            } else {
                set(from, nil)
            }
        }
        set(part, item)
        focus = part
        return true
    }

    /// Turns the right or the one below on, with a tab not on show, which
    /// has the keyboard; or, when none is left, has it wait for the new
    /// shell the caller launches with `request`, a number of its own for
    /// each launch (#189).
    public mutating func turnOn(_ part: SplitPart, members: [String], request: Int) -> TurnedOn {
        if parts(in: members).contains(part), let shown = tab(in: part, members: members) {
            focus = part
            return .shown(shown)
        }
        let shown = onShow(members: members)
        if let free = members.first(where: { !shown.contains($0) }) {
            // The left keeps what it shows, picked or not.
            main = tab(in: .main, members: members)
            set(part, free)
            focus = part
            return .shown(free)
        }
        waits.removeAll { $0.part == part }
        waits.append(Wait(part: part, request: request))
        return .waiting
    }

    /// Turns the right or the one below off, its tab still running and
    /// still in the strip; a part waiting for a new shell waits no more.
    public mutating func turnOff(_ part: SplitPart) {
        guard part != .main else { return }
        set(part, nil)
        if focus == part { focus = .main }
    }

    /// The shares the dividers give, kept within what can still be read.
    public mutating func setShares(across: Double? = nil, down: Double? = nil) {
        if let across { self.across = min(max(across, 0.15), 0.85) }
        if let down { self.down = min(max(down, 0.15), 0.9) }
    }

    // MARK: Waiting for a new shell

    /// The host made the shell of a launch, and gave its request back
    /// (#189): the part waiting for it shows it once it is in the strip.
    /// False when no part here waits for that request.
    @discardableResult
    public mutating func launched(request: Int, shell: String) -> Bool {
        guard let index = waits.firstIndex(where: { $0.request == request && $0.shell == nil }) else { return false }
        waits[index].shell = shell
        return true
    }

    /// A tab put in front, or new in the strip: the part waiting for it,
    /// the one it was launched for, shows it with the keyboard (#189). A
    /// session launched for no part is never taken. The part, or nil when
    /// none took it.
    public mutating func takeNew(_ item: String, members: [String]) -> SplitPart? {
        guard members.contains(item), !onShow(members: members).contains(item),
            let index = waits.firstIndex(where: { $0.shell == item })
        else { return nil }
        let part = waits.remove(at: index).part
        set(part, item)
        focus = part
        return part
    }

    /// The launch asked with this request failed, said by the host's error
    /// for it: the part waiting for it waits no more, the others still do.
    public mutating func stopWaiting(request: Int) { waits.removeAll { $0.request == request } }

    /// No part waits any more: the connection to the host went.
    public mutating func stopWaiting() { waits = [] }

    // MARK: Keeping up with the tabs

    /// After the project's tabs changed: a part whose tab ended closes; a
    /// part waiting takes the shell launched for it, put in front or not
    /// (#189), and waits no more when that shell is not here (it ended
    /// before it was shown, or was started in another folder); the left,
    /// its tab ended, takes `next`, the one before it in the strip, or the
    /// first not on show; with every other one on show it takes the right's,
    /// else the one below, which closes (#188).
    public mutating func tidy(members: [String], next: String? = nil) {
        if let right, !members.contains(right) { set(.right, nil) }
        if let below, !members.contains(below) { set(.below, nil) }
        for wait in waits { if let shell = wait.shell { _ = takeNew(shell, members: members) } }
        waits.removeAll { $0.shell != nil }
        if main.map(members.contains) != true {
            main = next.flatMap { members.contains($0) && $0 != right && $0 != below ? $0 : nil }
        }
        if tab(in: .main, members: members) == nil, let moved = right ?? below {
            set(moved == right ? .right : .below, nil)
            main = moved
        }
        focus = focusedPart(members: members)
    }

    private mutating func set(_ part: SplitPart, _ item: String?) {
        switch part {
        case .main: main = item
        case .right: right = item
        case .below: below = item
        }
        waits.removeAll { $0.part == part }
    }
}

/// What a tab's menu says of the parts, and why a move it asks for is
/// refused (principle 9).
public enum TabSplitWords {
    public static let left = "Show on the Left"
    public static let right = "Show on the Right"
    public static let below = "Show Below"
    /// The left's tab asked to move to a part that was off, with no other
    /// tab free to take its place on the left (#188).
    public static let leftKeepsIt = "The left always shows a tab, and this project has none free to take this one's place. Open another agent or shell first."
}
