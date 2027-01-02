import AgentTermProtocol
import Foundation
import WatchConnectivity

/// What the watch asks this iPhone, and what the iPhone tells it: the watch
/// cannot reach the Mac by itself. iOS wakes the app for a question of the
/// watch's.
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()

    /// As iOS asks: activated as the app launches, before it is over.
    func start() {
        #if DEBUG && targetEnvironment(simulator)
        SimulatedWatchLink.serve { await Self.answer($0) }
        #endif
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// What the watch is to know, told again once it can be: the link comes
    /// up after the app does, and the watch's app may be installed later.
    private let lock = NSLock()
    private var latest: WatchReply?

    /// Tells the watch's app and its complication, asleep or not.
    func tell(_ reply: WatchReply) {
        let isNew = lock.withLock {
            defer { latest = reply }
            return latest != reply
        }
        if isNew { tellLatest() }
    }

    private func tellLatest() {
        guard WCSession.isSupported(), let reply = lock.withLock({ latest }) else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled, let data = try? JSONEncoder().encode(reply) else { return }
        do {
            try session.updateApplicationContext([WatchReply.key: data])
        } catch {
            NSLog("AgentTerm: the watch was not told (\(error.localizedDescription))")
        }
    }

    func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        Task { replyHandler(await Self.answer(data)) }
    }

    private static func answer(_ data: Data) async -> Data {
        let reply = await reply(to: try? JSONDecoder().decode(WatchRequest.self, from: data))
        return (try? JSONEncoder().encode(reply)) ?? Data()
    }

    @MainActor private static func reply(to request: WatchRequest?) async -> WatchReply {
        let model = PhoneModel.shared
        do {
            switch request {
            case .agents: break
            case .answer(let session, let digest, let text): try await model.send(text, to: session, digest: digest)
            case nil: return .failed(.refused("Update AgentTerm on your iPhone and your watch: they did not understand each other."))
            }
            let cards = try await model.agentsNow()
            return .agents(WatchAgents(mac: model.current?.name ?? "Computer", cards: cards, at: Date()))
        } catch {
            return .failed(error as? AgentErrand.Failure ?? .refused(error.localizedDescription))
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { tellLatest() }
    func sessionWatchStateDidChange(_ session: WCSession) { tellLatest() }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    /// Another watch was put on: asked anew for that one.
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
