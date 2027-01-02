#if os(macOS)
import AgentTermProtocol
import Foundation

/// What the sessions write: kept, sent to who looks at them, and written out
/// again for one that attaches.
extension HostServer {
    /// `request`: the `CreateRequest.requestID` of the `create` that made
    /// the session, for its creator (#189).
    func attach(_ client: Client, to session: Session, size: TermSize, have: Int? = nil, history: Int? = nil, request: Int? = nil) {
        client.attached.insert(session.info.id)
        client.behind[session.info.id] = nil
        // Watching is not using: this only sets the size if nobody else is attached.
        let changed = session.arbiter.update(client.id, size: size)
        if changed {
            session.info.size = session.arbiter.currentSize
            session.process.resize(session.info.size)
            let size = session.info.size, mirror = session.mirror
            session.mirrorQueue.async {
                mirror.resize(size)
                session.packLinesLater()
            }
        }
        send(.attached(session.info, request: request), to: client)
        let id = session.info.id
        // A count out of range is no count (#271): `written - have` would
        // stop the host.
        if let have, have >= 0, have <= session.written, session.written - have <= session.scrollback.count {
            // A client that was here before, a phone after its network
            // changed: its terminal has all up to `have`, so only what came
            // since is sent, not a screen it would only draw again.
            client.awaitingScreen[id] = nil
            sendReplay(session.scrollback.suffix(session.written - have), of: session, from: have, above: nil, to: client)
            return
        }
        sendScreen(of: session, history: history, to: client)
    }

    /// The screen as it is now, with the lines above it, written out for the
    /// size the session has, on the session's own queue. To the client it is
    /// output like any other, and it counts on from the end of it as it
    /// would after the session's own; what the session writes meanwhile
    /// follows it.
    func sendScreen(of session: Session, history: Int?, to client: Client) {
        let id = session.info.id
        attachments += 1
        let attachment = attachments
        client.awaitingScreen[id] = (attachment, [])
        let written = session.written
        let mirror = session.mirror
        session.mirrorQueue.async { [weak self] in
            let replay = mirror.snapshot(linesAbove: history)
            let above = mirror.linesAbove
            session.packLinesLater()
            self?.queue.async {
                guard let self, let session = self.sessions[id], let waiting = client.awaitingScreen[id], waiting.attach == attachment,
                    client.attached.contains(id)
                else { return }
                client.awaitingScreen[id] = nil
                self.sendReplay(replay, of: session, from: written - replay.count, above: above, to: client)
                for frame in waiting.output { self.send(frame, to: client) }
            }
        }
    }

    func sendReplay(_ replay: Data, of session: Session, from: Int, above: Int?, to client: Client) {
        send(.replaying(session: session.info.id, from: from, above: above), to: client)
        // In pieces: the whole of it may be larger than one message may be.
        var start = replay.startIndex
        while start < replay.endIndex {
            let end = replay.index(start, offsetBy: Self.replayPiece, limitedBy: replay.endIndex) ?? replay.endIndex
            send(DataFrame(kind: .output, session: session.info.id, payload: Data(replay[start..<end])), to: client)
            start = end
        }
        // The replay holds the questions the program once asked its terminal
        // (which terminal are you, where is the cursor). The client must not
        // answer those again: the answers would reach the program as if they
        // were typed. This marks where the replay ends.
        send(.replayed(session: session.info.id), to: client)
        announceSize(of: session)
    }

    /// How much of a replay goes in one message. Well under what a message
    /// may hold, and small enough that live output is not kept waiting.
    private static let replayPiece = 256 * 1024

    func record(_ data: Data, in session: Session) {
        var typedAfter = 0.3
        if let startup = session.pendingStartup {
            // Run first, a line at a time with Return, as a person types
            // them; what is to be typed after it waits a little longer.
            session.pendingStartup = nil
            typedAfter = 0.6
            let lines = startup.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r") + "\r"
            queue.asyncAfter(deadline: .now() + 0.3) { [weak session] in session?.process.write(Data(lines.utf8)) }
        }
        if let typed = session.pendingTyped {
            // The shell has started to write its prompt: typed a moment
            // later, once the prompt is out, and never with Return.
            session.pendingTyped = nil
            let text = typed.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            queue.asyncAfter(deadline: .now() + typedAfter) { [weak session] in session?.process.write(Data(text.utf8)) }
        }
        let mirror = session.mirror
        let count = data.count
        session.mirrorBacklog += count
        mostEverBehind = max(mostEverBehind, session.mirrorBacklog)
        // The emulator is slower than a program that prints without end:
        // past the bound the program waits for it, as a terminal that cannot
        // keep up makes it wait, rather than the host keeping all (#327).
        // Paused before the bound: what was read ahead still comes.
        if session.mirrorBacklog > Self.mirrorMostBehind - PTYProcess.mostReadAhead { session.process.pauseReading() }
        session.mirrorQueue.async { [weak self, weak session] in
            mirror.feed(data)
            session?.packLinesLater()
            self?.queue.async {
                guard let session else { return }
                session.mirrorBacklog -= count
                if session.mirrorBacklog <= Self.mirrorMostBehind / 2 { session.process.resumeReading() }
            }
        }
        session.scrollback.append(data)
        session.written += data.count
        lookAtAgentLinksSoon()
        if session.asked != nil { lookAtQuestionsSoon(in: session) }
        let frame = DataFrame(kind: .output, session: session.info.id, payload: data)
        for id in session.arbiter.clients {
            guard let client = clients[id] else { continue }
            // A client that does not read is not sent more of it, and is
            // caught up from here once it reads again (#270).
            if client.behind[session.info.id] != nil { continue }
            if client.unsent > Self.mostUnsent, client.awaitingScreen[session.info.id] == nil {
                client.behind[session.info.id] = session.written - data.count
                continue
            }
            // After its screen, which is still being written out.
            if client.awaitingScreen[session.info.id] != nil {
                client.awaitingScreen[session.info.id]?.output.append(frame)
            } else {
                send(frame, to: client)
            }
        }
    }
}
#endif
