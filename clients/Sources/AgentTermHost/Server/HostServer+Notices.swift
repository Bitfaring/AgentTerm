#if os(macOS)
import AgentTermProtocol
import Foundation

/// Notices, on every device (#66), and whether someone is at the Mac
/// (#22, #24).
extension HostServer {
    /// Five minutes without a key or the pointer, and no app in front: no
    /// one is at the Mac.
    static let idleBeforeAway: TimeInterval = 5 * 60

    /// A client typed, took a session or said it was used.
    func used(by client: Client) {
        let onDevice = client.identity != .local
        guard onDevice != usedOnDevice else { return }
        usedOnDevice = onDevice
        updateMacInUse()
    }

    /// Works it out again, and tells every client when it changed.
    func updateMacInUse() {
        let front = clients.values.contains { $0.authenticated && $0.inFront }
        let idle = configuration.idleSeconds()
        let now = !usedOnDevice && (front || idle.map { $0 < Self.idleBeforeAway } ?? true)
        guard now != macInUse else { return }
        macInUse = now
        for client in clients.values where client.authenticated { send(.macInUse(now), to: client) }
    }

    /// Who a client is told for: the Mac's own app, or a paired device. A
    /// client that does not say what it is is told none.
    func noticeKey(of client: Client) -> String? {
        guard client.kind != nil, let identity = client.identity else { return nil }
        switch identity {
        case .local: return "local"
        case .device(let id): return id
        }
    }

    /// The devices connected with their app in front: the others are
    /// away, and told through Apple (#66). A device whose app went to the
    /// background is away though its connection may still be open (#190).
    var presentDevices: Set<String> {
        Set(
            clients.values.compactMap { client -> String? in
                if case .device(let id) = client.identity, !client.away { return id }
                return nil
            })
    }

    func updateNotices(_ list: [SessionInfo]) {
        let (new, handled) = notices.update(sessions: list, now: configuration.now())
        for notice in new { tellEveryone(notice) }
        for notice in handled { tellHandled(notice) }
    }

    /// A new notice: to every client at once, and when it alerts,
    /// a notification on every device at once too: nothing waits, whoever
    /// is at the Mac (the owner's decision, 2026-11-22, #234).
    func tellEveryone(_ notice: Notice) {
        for client in clients.values where client.authenticated && noticeKey(of: client) != nil {
            send(.notice(notice), to: client)
        }
        guard notice.alerts else { return }
        // An agent's waits, to see whether the user acts meanwhile (#322):
        // one handled by then is not shown (`alert` asks).
        guard notice.waitsToAlert, configuration.alertDelay > 0 else { return alert(notice.id) }
        let id = notice.id
        queue.asyncAfter(deadline: .now() + configuration.alertDelay) { [weak self] in self?.alert(id) }
    }

    /// A notification on every device, over the connection or, for a
    /// device that is away, through Apple: only that way for one in the
    /// background (#190), so it is not shown twice.
    private func alert(_ id: UInt64) {
        guard let notice = notices.pending(id) else { return }
        notices.becameDue(id)
        var reached: Set<String> = []
        for client in clients.values where client.authenticated && !client.away {
            guard let key = noticeKey(of: client), !reached.contains(key) else { continue }
            send(.noticeAlert(id: id, notice: notice), to: client)
            reached.insert(key)
        }
        for key in reached { notices.told(id, to: key, throughApple: false) }
        for device in Set(push.targets.keys).subtracting(presentDevices) {
            guard let item = push.push(notice, to: device) else { continue }
            notices.told(id, to: device, throughApple: true)
            sendPush(item)
        }
    }

    /// What alerted that this client was not shown, here or through
    /// Apple: on connecting, and for a device back in front (#190).
    func tellUntold(_ client: Client) {
        guard let key = noticeKey(of: client) else { return }
        for notice in notices.untold(to: key) {
            send(.noticeAlert(id: notice.id, notice: notice), to: client)
            notices.told(notice.id, to: key, throughApple: false)
        }
    }

    /// Handled: taken away on every client, and from the devices that had
    /// it through Apple and are away.
    func tellHandled(_ notice: Notice) {
        guard let handled = notice.handled else { return }
        for client in clients.values where client.authenticated && noticeKey(of: client) != nil {
            send(.noticeHandled(id: notice.id, handled: handled), to: client)
        }
        for device in notices.pushedTo(notice.id) where !presentDevices.contains(device) {
            if let item = push.takeBack(notice.id, from: device) { sendPush(item) }
        }
    }

    func handleNotices(_ handled: [Notice]) {
        for notice in handled { tellHandled(notice) }
    }

    func sendPush(_ item: PushCenter.Push) {
        FileHandle.standardError.write(Data(PushCenter.logLine(item).utf8))
        push.send(item) { [weak self] reason, forgotten in
            self?.queue.async { self?.pushFailed(device: item.device, reason: reason, forgotten: forgotten) }
        }
    }

    /// Said in the banner of both apps (principle 3), once for each device:
    /// a newer failure takes the place of an earlier one not seen yet.
    private func pushFailed(device: String, reason: String, forgotten: Bool) {
        let name = registry.devices().first { $0.id == device }?.name ?? "a device"
        let then = forgotten ? " It is no longer told through Apple until its app connects again." : ""
        let failure = PartFailure(part: .push, name: name, at: configuration.now(), restarted: false, reason: "The relay said: \(reason).\(then)")
        // One for the device, the newest, in the banner; and one notice
        // while that one is not dismissed, not one per notification the
        // relay did not take (#272).
        let said = failures.contains { $0.part == .push && $0.name == name }
        failures.removeAll { $0.part == .push && $0.name == name }
        guard said else { return report(failure) }
        failures.append(failure)
        failures = Array(failures.suffix(FailureLog.limit))
        saveFailures()
        broadcastFailures()
    }

    func sendPushState(_ state: PushState, toDevice device: String) {
        for client in clients.values where client.identity == .device(id: device) { send(.pushState(state), to: client) }
    }

    /// What an agent said was seen on a device.
    func seen(_ id: SessionID, state: AgentState, by client: Client) {
        // Only what the agent still says: what it said before is gone
        // from every device already.
        guard let session = sessions[id], let now = session.info.state, now.isNamed(by: state) else { return }
        let state = now
        noticesSeen[id] = state
        // Shown on one device is shown: no longer unseen on any (#67).
        if case .done = state, session.info.unseen == true {
            session.info.unseen = nil
            broadcastSessions()
        }
        for other in clients.values where other.authenticated && other !== client { send(.noticeSeen(session: id, state: state), to: other) }
        // Its notice is handled, on every device (#66).
        handleNotices(notices.handle(session: id, state: state, how: .opened, now: configuration.now()))
    }
}
#endif
