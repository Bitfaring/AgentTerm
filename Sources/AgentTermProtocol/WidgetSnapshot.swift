import Foundation

/// What the iPhone's home screen and lock screen widgets show: the agents'
/// states and what their accounts have left, as the app last had them from
/// the Mac. A widget reaches no Mac by itself, so it always says from when
/// its figures are. As in the Live Activity, only the sessions' names, never
/// what an agent said.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// One agent's account.
    public struct Account: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        public var usage: AccountUsage

        public init(name: String, usage: AccountUsage) {
            self.name = name
            self.usage = usage
        }

        public var id: String { usage.agent }
    }

    /// The device's own name for the Mac, to take it back when the Mac is
    /// forgotten.
    public var macID: String
    public var mac: String
    public var agents: AgentsStatus
    public var accounts: [Account]
    /// The names of the sessions that work. Here and not in `AgentsStatus`,
    /// which the host also pushes through Apple in the clear.
    public var workingNames: [String]?
    /// When the app last had it from the Mac.
    public var at: Date
    /// Nothing but the Mac's name is in it: the widgets are part of Pro.
    public var needsPro: Bool?

    /// What is kept without Pro.
    public static func locked(macID: String, mac: String, at: Date) -> WidgetSnapshot {
        var snapshot = WidgetSnapshot(macID: macID, mac: mac, agents: AgentsStatus(), accounts: [], at: at)
        snapshot.needsPro = true
        return snapshot
    }

    public init(macID: String, mac: String, agents: AgentsStatus, accounts: [Account], workingNames: [String] = [], at: Date) {
        self.macID = macID
        self.mac = mac
        self.agents = agents
        self.accounts = accounts
        self.workingNames = workingNames
        self.at = at
    }

    /// The names a widget lists of the sessions that work.
    public static func workingNames(of sessions: [SessionInfo]) -> [String] {
        Array(sessions.filter { $0.state?.isWorking == true }.map(\.displayName).prefix(5))
    }

    /// A session by its name, and what it does.
    public struct Name: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case waiting, working, done }
        public var kind: Kind
        public var name: String

        public init(_ kind: Kind, _ name: String) {
            self.kind = kind
            self.name = name
        }
    }

    /// The sessions a widget with room for `most` names lists: those that
    /// wait first, then those that work, then those that are done; where not
    /// all fit, each kind there is keeps a row.
    public func names(most: Int) -> [Name] {
        let kinds = [agents.waiting.map { Name(.waiting, $0) }, (workingNames ?? []).map { Name(.working, $0) }, agents.doneNames.map { Name(.done, $0) }].filter { !$0.isEmpty }
        var names: [Name] = []
        for (index, kind) in kinds.enumerated() {
            let after = kinds.count - index - 1
            names += kind.prefix(max(1, most - names.count - after))
        }
        return Array(names.prefix(most))
    }

    /// The accounts a widget shows: each as its service reported it, or,
    /// until the service has answered and when it cannot be asked, by the
    /// limits its sessions recorded, as in the band under a terminal.
    public static func accounts(known: [String: AccountUsage], sessions: [SessionInfo], name: (String) -> String) -> [Account] {
        var accounts = known
        for (agent, own) in Dictionary(grouping: sessions, by: { $0.agent ?? "" }) where !agent.isEmpty {
            guard accounts[agent]?.groups.first?.limits.isEmpty ?? true, let recorded = AccountUsage(agent: agent, recordedBy: own) else { continue }
            accounts[agent] = recorded
        }
        return accounts.values.sorted { $0.agent < $1.agent }.map { Account(name: name($0.agent), usage: $0) }
    }

    /// Whether it says the same as another, whenever each was taken.
    public func says(theSameAs other: WidgetSnapshot?) -> Bool {
        guard var other else { return false }
        other.at = at
        return self == other
    }

    /// One limit as a widget shows it at a given moment.
    public struct Limit: Equatable, Sendable, Identifiable {
        public var id: String
        public var agent: String
        public var title: String
        public var usedPercent: Double
        /// How much of its bar is filled, from 0 to 100: what `text` counts,
        /// used or left, as in the band under a terminal.
        public var filledPercent: Double
        /// "55% used", or that it started over since: how much of the new
        /// one is used is not known here, and not guessed.
        public var text: String
        public var hasReset: Bool
        public var resetsAt: Date?
    }

    /// The accounts' main limits, each agent's first two (as its band shows
    /// them first), at `date`.
    public func limits(at date: Date, each most: Int = 2) -> [Limit] {
        accounts.flatMap { account in
            (account.usage.groups.first?.limits ?? []).prefix(most).map { limit in
                let hasReset = limit.resetsAt.map { $0 <= date } ?? false
                return Limit(
                    id: "\(account.id)-\(limit.id)", agent: account.name, title: limit.shortTitle, usedPercent: hasReset ? 0 : limit.usedPercent,
                    filledPercent: hasReset ? 0 : min(100, account.usage.showsRemaining ? limit.leftPercent : max(0, limit.usedPercent)),
                    text: hasReset ? "Reset" : account.usage.percentText(limit), hasReset: hasReset, resetsAt: limit.resetsAt)
            }
        }
    }

    /// The limit nearest its end at `date`, for a widget with room for one.
    public func tightest(at date: Date) -> Limit? {
        limits(at: date, each: .max).filter { !$0.hasReset }.max { $0.usedPercent < $1.usedPercent }
    }

    /// When what a widget shows changes by itself: now, and as each limit
    /// starts over, the nearest ones.
    public func moments(from now: Date) -> [Date] {
        let resets = Set(accounts.flatMap(\.usage.limits).compactMap(\.resetsAt).filter { $0 > now })
        return [now] + resets.sorted().prefix(8)
    }
}

/// The words of the widgets.
public enum WidgetWords {
    public static let agentsName = "Agents"
    public static let agentsAbout = "What the agents on your Mac are doing, and which one waits for you."
    public static let usageName = "Usage Limits"
    public static let usageAbout = "How much of your agents' limits is used, and when they reset."
    public static let nothingYet = "Open AgentTerm to fill this in."
    public static let noUsage = "No usage limits known yet."

    /// From when the figures are: the time today, the day before that.
    public static func asOf(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return calendar.isDate(date, inSameDayAs: now) ? "As of \(time)" : "As of \(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
    }
}
