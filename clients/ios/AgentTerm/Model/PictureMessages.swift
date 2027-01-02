import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Messages with pictures for the agents of one computer: the pictures that
/// wait over the field of each session, and the message on its way. Not the
/// field's own, as the field is another one once the phone is turned.
@MainActor
final class PictureMessages: ObservableObject {
    /// By the name a session's drafts have, which no later session takes.
    @Published private var waiting: [String: [PictureToSend]] = [:]
    /// Sent, and not all with the agent yet.
    @Published private var going: Set<String> = []
    /// Why the last one was not sent.
    @Published private var problems: [String: String] = [:]
    /// Where pictures are being picked from, on screen.
    enum Source { case library, camera }
    @Published var source: Source?
    private unowned let link: MacLink

    init(_ link: MacLink) { self.link = link }

    private func key(_ session: SessionID) -> String { link.draftKey(for: session) ?? "" }

    func of(_ session: SessionID) -> [PictureToSend] { waiting[key(session)] ?? [] }
    func areGoing(to session: SessionID) -> Bool { going.contains(key(session)) }
    func problem(of session: SessionID) -> String? { problems[key(session)] }
    func forgetProblem(of session: SessionID) { if problem(of: session) != nil { problems[key(session)] = nil } }
    func remove(_ picture: PictureToSend, from session: SessionID) { waiting[key(session)]?.removeAll { $0 == picture } }

    func keep(_ kept: Set<String>) {
        if !Set(waiting.keys).isSubset(of: kept) { waiting = waiting.filter { kept.contains($0.key) } }
        if !Set(problems.keys).isSubset(of: kept) { problems = problems.filter { kept.contains($0.key) } }
    }

    /// Picked, taken or pasted: they wait over the field.
    func add(_ found: [Data], to session: SessionID) {
        let key = key(session)
        guard !key.isEmpty else { return }
        problems[key] = nil
        Task {
            for data in found {
                guard let picture = await PictureToSend.make(from: data) else {
                    problems[key] = PictureWords.unreadable
                    continue
                }
                guard waiting[key, default: []].count < SentPicture.mostAtOnce else {
                    problems[key] = PictureWords.tooMany(SentPicture.mostAtOnce)
                    break
                }
                waiting[key, default: []].append(picture)
            }
        }
    }

    func say(_ problem: String, of session: SessionID) { problems[key(session)] = problem }

    // MARK: Sending

    /// The computer has the pictures first, each in a file there; then the
    /// agent is given their paths and the message. All of it stays over the
    /// field and in it until then, and when it cannot be sent.
    func send(_ message: String, to session: SessionID) {
        let key = key(session), pictures = waiting[key] ?? []
        guard !key.isEmpty, !pictures.isEmpty, !going.contains(key) else { return }
        problems[key] = nil
        going.insert(key)
        Task {
            defer { going.remove(key) }
            do {
                _ = try agentTakes(session)
                var paths: [String] = []
                for picture in pictures { paths.append(try await link.files.send(picture.data, to: session)) }
                let terminal = try agentTakes(session)
                let isPasted = terminal.bracketedPasteMode
                for path in paths { terminal.type(Array(SentPicture.typed(path, bracketedPaste: isPasted).utf8)) }
                if !message.isEmpty { terminal.type(Array(SentText.text(message, bracketedPaste: isPasted).utf8)) }
                try await Task.sleep(for: .seconds(SentPicture.pause))
                // A Return now would be another answer than the user's, if
                // the agent began to ask, or a command, if it ended.
                do { try agentTakes(session).type([0x0d]) } catch {
                    guard link.status == .connected else { throw ComputerFiles.Problem(PictureWords.lostOnTheWay) }
                    problems[key] = PictureWords.notSubmitted
                }
                if !message.isEmpty { link.model.prompts.sent(message) }
                waiting[key] = nil
                link.setComposeDraft("", for: session)
            } catch {
                problems[key] = PictureWords.notSent(error.localizedDescription)
            }
        }
    }

    /// The session's terminal, when its agent would take a message now: a
    /// shell would run it, and a question would be answered by it.
    private func agentTakes(_ session: SessionID) throws -> TerminalController {
        guard link.status == .connected else { throw ComputerFiles.Problem(FileWords.notConnected(link.name)) }
        guard let info = link.session(session), info.agent ?? info.typedAgent != nil else { throw ComputerFiles.Problem(PictureWords.noAgent) }
        if case .held = ComposeSend.send(state: info.state, side: .prompt) { throw ComputerFiles.Problem(PictureWords.itAsks) }
        guard let terminal = link.controller, terminal.session == session else { throw ComputerFiles.Problem(PictureWords.left) }
        return terminal
    }
}
