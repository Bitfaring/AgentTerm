#if os(macOS)
import AgentTermProtocol
import Foundation

/// What each agent's account has used and has left, as its service last
/// said. Used on the host's queue; the services are asked off it.
final class AccountUsageKeeper {
    /// How old an answer may get while its agent has a session.
    static let interval: TimeInterval = 300
    private let fetch: ((String) -> AccountUsage?)?
    private let queue: DispatchQueue
    private let workQueue: DispatchQueue
    /// A service said something else than before.
    var changed: ([AccountUsage]) -> Void = { _ in }

    private var usage: [String: AccountUsage] = [:]
    private var asked: [String: Date] = [:]
    private var asking: Set<String> = []

    init(fetch: ((String) -> AccountUsage?)?, queue: DispatchQueue, workQueue: DispatchQueue) {
        self.fetch = fetch
        self.queue = queue
        self.workQueue = workQueue
    }

    /// Asks the services of the agents that have a session, where the last
    /// answer is older than `age`.
    func refresh(_ agents: Set<String>, olderThan age: TimeInterval = AccountUsageKeeper.interval) {
        guard let fetch else { return }
        let now = Date()
        for agent in agents where !asking.contains(agent) {
            if let last = asked[agent], now.timeIntervalSince(last) < age { continue }
            asking.insert(agent)
            asked[agent] = now
            workQueue.async { [weak self] in
                let answer = fetch(agent)
                self?.queue.async {
                    guard let self else { return }
                    self.asking.remove(agent)
                    guard var answer else { return }
                    // An answer that failed keeps the figures already known,
                    // with their age, and says what went wrong.
                    if answer.problem != nil, answer.groups.isEmpty, let known = self.usage[agent], !known.groups.isEmpty {
                        var kept = known
                        kept.problem = answer.problem
                        answer = kept
                    }
                    guard self.usage[agent] != answer else { return }
                    self.usage[agent] = answer
                    self.changed(self.list)
                }
            }
        }
    }

    var list: [AccountUsage] { usage.values.sorted { $0.agent < $1.agent } }
}
#endif
