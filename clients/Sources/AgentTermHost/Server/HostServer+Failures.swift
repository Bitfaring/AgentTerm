#if os(macOS)
import AgentTermProtocol
import Foundation

/// What stopped without being asked to: kept until someone has seen it, and
/// how the host before this one ended.
extension HostServer {
    /// Reads what the host before this one left, reports it if it died,
    /// and notes that this one runs. Returns how often the hosts before it
    /// died lately when that is too often for this one to run.
    func noteStart(now: Date = Date()) -> Int? {
        guard let directory = configuration.stateDirectory else { return nil }
        failures = FailureLog.read(in: directory)
        let file = HostMarker.file(in: directory, port: remote.port)
        var deaths: [Date] = []
        if let found = HostMarker.read(file), !found.marker.isRunning {
            // It left its marker, so it did not stop as asked: it was
            // killed or it crashed, and its sessions ended with it. Whoever
            // started this host started it again.
            deaths = HostMarker.recent(found.marker.deaths + [found.aliveAt], now: now)
            // Broken means three times in sixty seconds, however the host
            // was started again: by the app, or by launchd with the app
            // closed. Then this one does not run.
            let broken = deaths.count >= HostMarker.deathsThatBreak
            failures.append(
                PartFailure(
                    part: .host, at: found.aliveAt, ended: found.marker.sessions, restarted: !broken, broken: broken, reason: found.marker.stopReason))
            failures = Array(failures.suffix(FailureLog.limit))
            FailureLog.write(failures, in: directory)
            if broken {
                // What is reported is kept; the deaths that were counted
                // are not, so the next start, which only the user makes
                // (opening the app, Try Again, logging in), runs.
                try? FileManager.default.removeItem(at: file)
                return deaths.count
            }
        }
        let marker = HostMarker(sessions: endedSessions(), deaths: deaths)
        marker.write(to: file)
        self.marker = marker
        markerFile = file
        // A client that came in while the listener was starting.
        if !failures.isEmpty { broadcastFailures() }
        return nil
    }

    /// The sessions as the marker names them: what would end with this host.
    private func endedSessions() -> [EndedSession] {
        sessions.values.map(\.info).sorted { $0.id < $1.id }.map(EndedSession.init)
    }

    /// Writes the marker again when what would end with the host changed.
    func updateMarker() {
        guard let file = markerFile, var marker else { return }
        let now = endedSessions()
        guard now != marker.sessions else { return }
        marker.sessions = now
        marker.write(to: file)
        self.marker = marker
    }

    func broadcastFailures() {
        for client in clients.values where client.authenticated { send(.failures(failures), to: client) }
        activity.update()
    }

    /// A part stopped without being asked to: kept until someone has seen
    /// it, and told to every client.
    func report(_ failure: PartFailure) {
        failures.append(failure)
        failures = Array(failures.suffix(FailureLog.limit))
        saveFailures()
        broadcastFailures()
        // To every device, and a notification when it stopped work (#66).
        if let notice = notices.report(failure, now: configuration.now()) { tellEveryone(notice) }
    }

    /// Seen, or over: gone from every device, its notice too.
    func takeBack(failure id: String) {
        guard let index = failures.firstIndex(where: { $0.id == id }) else { return }
        failures.remove(at: index)
        saveFailures()
        broadcastFailures()
        handleNotices(notices.handle(failure: id, now: configuration.now()))
    }

    func saveFailures() {
        if let directory = configuration.stateDirectory { FailureLog.write(failures, in: directory) }
    }

    /// Why a session's program ended, when it did not end by itself or as
    /// asked: killed, or crashed. `code` is what the session reports, 128
    /// and the signal for a program a signal ended. A signal the user sends
    /// from the keyboard (Control C) or the host sends to close it is not
    /// such an end.
    static func unexpectedEnd(code: Int32) -> String? {
        guard code > 128 else { return nil }
        switch code - 128 {
        case SIGKILL: return "It was killed (SIGKILL), by macOS or by another program."
        case SIGSEGV: return "It crashed (SIGSEGV)."
        case SIGBUS: return "It crashed (SIGBUS)."
        case SIGILL: return "It crashed (SIGILL)."
        case SIGABRT: return "It crashed (SIGABRT)."
        case SIGTRAP: return "It crashed (SIGTRAP)."
        case SIGFPE: return "It crashed (SIGFPE)."
        default: return nil
        }
    }

    /// Sessions of Claude Code whose usage the status line relay could not
    /// save: reported once each, until it saves again.
    func checkStatusLines() {
        for session in sessions.values where session.info.agent == "claude" {
            guard let file = usageFile(for: session.info.id) else { continue }
            let problem = StatusLineRelay.failureFile(for: file.path)
            guard let said = FileManager.default.contents(atPath: problem) else {
                session.usageFailureReported = false
                continue
            }
            guard !session.usageFailureReported else { continue }
            session.usageFailureReported = true
            let reason = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            report(
                PartFailure(
                    part: .statusLine, name: session.info.displayName, at: Date(), restarted: false,
                    reason: "Its usage band keeps the figures it had." + (reason.isEmpty ? "" : " " + reason)))
        }
    }

    /// Stops the host, its marker saying why for the host that follows.
    func stopItself(because reason: String) {
        if var marker, let file = markerFile {
            marker.stopReason = reason
            marker.write(to: file)
            self.marker = marker
        }
        NSLog("agenttermd: \(reason) Stopping, to be started again.")
        configuration.stopItself()
    }
}
#endif
