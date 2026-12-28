import AgentTermProtocol
import UIKit

/// Asked without the app in front, by Siri, Shortcuts or the watch: who
/// waits for the Mac to say its sessions anew, and for what became of an
/// answer. What is sent, and over which connection, is `PhoneModel`'s.
@MainActor
final class Errands {
    /// How long the Mac may take to be reached. iOS gives an app it woke for
    /// this about half a minute.
    private static let timeout: Duration = .seconds(12)
    /// How soon the Mac refuses what an agent no longer takes. It says
    /// nothing of what it typed but the agent's next state.
    private static let refusalTimeout: Duration = .seconds(2)

    private var sessionWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// Connected again for them already: a connection the app left behind
    /// may be found dead first.
    private var reconnected = false
    /// What was just sent, until the Mac refuses it or its agent moves on.
    private var answerWaiter: (id: UUID, session: SessionID, digest: String, told: CheckedContinuation<Void, Error>)?

    /// Keeps iOS from putting the app to sleep before `work` is over.
    func awake<T>(_ work: () async throws -> T) async rethrows -> T {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Errand")
        defer { UIApplication.shared.endBackgroundTask(task) }
        return try await work()
    }

    /// Until the Mac has said its sessions, which `ask` has it do.
    func sessionsSaid(by mac: String, ask: () -> Void) async throws {
        let id = UUID()
        try await withCheckedThrowingContinuation { waiter in
            sessionWaiters[id] = waiter
            ask()
            Task {
                try? await Task.sleep(for: Self.timeout)
                sessionWaiters.removeValue(forKey: id)?.resume(throwing: AgentErrand.Failure.unreachable(mac))
            }
        }
    }

    /// Until what `send` sends is taken: refused in time, or not.
    func answerTaken(by session: SessionID, in digest: String, send: () -> Void) async throws {
        try await withCheckedThrowingContinuation { told in
            // One at a time: one before it was not refused so far.
            answerWaiter?.told.resume()
            let id = UUID()
            answerWaiter = (id, session, digest, told)
            send()
            Task {
                try? await Task.sleep(for: Self.refusalTimeout)
                if answerWaiter?.id == id { answerTold(nil) }
            }
        }
    }

    private func answerTold(_ failure: AgentErrand.Failure?) {
        guard let waiter = answerWaiter else { return }
        answerWaiter = nil
        if let failure { waiter.told.resume(throwing: failure) } else { waiter.told.resume() }
    }

    /// The Mac refused something, in its words: false when nobody here
    /// waits to hear that.
    func refused(_ text: String) -> Bool {
        guard answerWaiter != nil, text == PushWords.movedOn || text == PermissionChoice.notShown else { return false }
        answerTold(text == PushWords.movedOn ? .movedOn : .refused(text))
        return true
    }

    /// The Mac said its sessions: those who asked go on.
    func heard(_ sessions: [SessionInfo]) {
        reconnected = false
        let waiters = sessionWaiters.values
        sessionWaiters = [:]
        for waiter in waiters { waiter.resume() }
        if let waiter = answerWaiter, sessions.first(where: { $0.id == waiter.session })?.state.map(PushNotice.digest) != waiter.digest { answerTold(nil) }
    }

    /// The connection closed: tried again once, when there is a Mac to
    /// `reconnect` to, then given up.
    func lost(_ mac: String?, reconnect: () -> Void) {
        let failure = AgentErrand.Failure.unreachable(mac ?? "The computer")
        answerTold(failure)
        guard !sessionWaiters.isEmpty else { return }
        if !reconnected, mac != nil {
            reconnected = true
            reconnect()
            return
        }
        reconnected = false
        let waiters = sessionWaiters.values
        sessionWaiters = [:]
        for waiter in waiters { waiter.resume(throwing: failure) }
    }
}
