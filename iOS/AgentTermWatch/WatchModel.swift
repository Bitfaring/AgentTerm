import AgentTermProtocol
import Foundation
import WatchConnectivity
import WidgetKit
import os

/// What the watch knows of the Mac's agents, and what it asks the iPhone.
@MainActor
final class WatchModel: NSObject, ObservableObject {
    @Published private(set) var agents = WatchStore.load()
    /// Why the last thing asked did not work.
    @Published var problem: String?
    @Published private(set) var isAsking = false
    /// The agent something is being sent to.
    @Published private(set) var sending: SessionID?

    private static let unreachable = "Your iPhone could not be reached. Keep it near, or on a network."
    /// How long the iPhone may take: it wakes, reaches the Mac and answers.
    /// WatchConnectivity itself waits for minutes, or says nothing at all.
    private static let mostWait: Duration = .seconds(40)
    private static let olderPhone = "Update AgentTerm on your iPhone: it did not understand the watch."

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func refresh() {
        guard !isAsking, Self.isLinked else { return }
        isAsking = true
        ask(.agents) { _ in self.isAsking = false }
    }

    /// Sends an agent its answer; `done` is told whether it was taken.
    func answer(_ card: AgentCard, with text: String, done: @escaping (Bool) -> Void) {
        guard sending == nil else { return }
        guard let digest = card.digest else { return done(false) }
        sending = card.session
        ask(.answer(session: card.session, digest: digest, text: text)) { sent in
            self.sending = nil
            done(sent)
        }
    }

    private func ask(_ request: WatchRequest, done: @escaping (Bool) -> Void) {
        guard let data = try? JSONEncoder().encode(request) else { return done(false) }
        Task {
            do {
                let reply = try await Self.delivered(data)
                done(heard(try? JSONDecoder().decode(WatchReply.self, from: reply)))
            } catch {
                problem = Self.unreachable
                done(false)
            }
        }
    }

    private static var isLinked: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if SimulatedWatchLink.isOn { return true }
        #endif
        return WCSession.default.activationState == .activated
    }

    /// The iPhone's reply, or an error once it was waited for long enough.
    private static func delivered(_ data: Data) async throws -> Data {
        #if DEBUG && targetEnvironment(simulator)
        if SimulatedWatchLink.isOn { return try await SimulatedWatchLink.ask(data) }
        #endif
        return try await withCheckedThrowingContinuation { waiter in
            // Told once: by the reply, the error or the time that is up.
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<Data, Error>?>(initialState: waiter)
            let tell: @Sendable (Result<Data, Error>) -> Void = { result in
                waiting.withLock { waiter in
                    defer { waiter = nil }
                    return waiter
                }?.resume(with: result)
            }
            WCSession.default.sendMessageData(data) {
                tell(.success($0))
            } errorHandler: {
                tell(.failure($0))
            }
            Task {
                try? await Task.sleep(for: mostWait)
                tell(.failure(WCError(.messageReplyTimedOut)))
            }
        }
    }

    /// Whether the iPhone did what was asked.
    @discardableResult
    private func heard(_ reply: WatchReply?) -> Bool {
        switch reply {
        case .agents(let agents):
            problem = nil
            keep(agents)
            return true
        case .failed(let failure):
            problem = failure.words
            // No Mac, or no Pro, any more: what was known goes too.
            if failure == .notPaired || failure == .needsPro { keep(nil) }
            return false
        case nil:
            problem = Self.olderPhone
            return false
        }
    }

    private func keep(_ agents: WatchAgents?) {
        self.agents = agents
        WatchStore.save(agents)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if state == .activated { self.refresh() } else { self.problem = Self.unreachable }
        }
    }

    /// The iPhone tells of a change by itself, the watch's app open or not.
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context[WatchReply.key] as? Data, let reply = try? JSONDecoder().decode(WatchReply.self, from: data) else { return }
        Task { @MainActor in self.heard(reply) }
    }
}
