import AgentTermClient
import AgentTermProtocol
import Foundation

/// What is asked of a computer about its files and its web servers, and who
/// waits for the answer. A picture sent, a file read and a page opened are
/// each asked once; the connection lost is an answer too.
@MainActor
final class ComputerFiles {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
    }

    private enum Answer {
        case picture(path: String?)
        case file(FileRead)
        case web(ports: [Int])
    }

    unowned let link: MacLink
    private var lastID = 0
    private var waiting: [Int: CheckedContinuation<Answer, Error>] = [:]

    init(_ link: MacLink) { self.link = link }

    /// The protocol since which a computer has these.
    static let since = 48

    /// Why nothing can be asked now; nil when it can.
    var problem: String? {
        if link.status == .connected { return link.hostVersion < Self.since ? FileWords.olderComputer(link.name) : nil }
        return FileWords.notConnected(link.name)
    }

    private func ask(_ message: (Int) -> ClientMessage) async throws -> Answer {
        if let problem { throw Problem(problem) }
        lastID += 1
        let id = lastID
        return try await withCheckedThrowingContinuation { waiter in
            waiting[id] = waiter
            link.connection?.send(message(id))
        }
    }

    private func answered(_ id: Int, _ answer: Answer, refusedFor problem: String? = nil) {
        waiting.removeValue(forKey: id)?.resume(with: problem.map { .failure(Problem($0)) } ?? .success(answer))
    }

    func pictureSaved(_ id: Int, path: String?, problem: String?) { answered(id, .picture(path: path), refusedFor: problem) }
    func fileRead(_ id: Int, _ file: FileRead) { answered(id, .file(file)) }
    func web(_ id: Int, ports: [Int], problem: String?) { answered(id, .web(ports: ports), refusedFor: problem) }

    /// The connection was lost: nobody answers any more.
    func lost() {
        let left = waiting.values
        waiting = [:]
        for waiter in left { waiter.resume(throwing: Problem(FileWords.notConnected(link.name))) }
    }

    /// Has the computer keep a picture for a session's agent; the path it is at there.
    func send(_ picture: Data, to session: SessionID) async throws -> String {
        guard case .picture(let path?) = try await ask({ .savePicture(id: $0, session: session, data: picture) }) else { throw Problem(FileWords.notAPicture) }
        return path
    }

    func read(_ path: String, of session: SessionID) async throws -> FileRead {
        guard case .file(let file) = try await ask({ .readFile(id: $0, session: session, path: path) }) else { throw Problem(FileWords.notReadable) }
        return file
    }

    /// Whether something answers on a port, and the others its pages may need.
    func web(port: Int) async throws -> [Int] {
        guard case .web(let ports) = try await ask({ .openWeb(id: $0, port: port) }) else { return [] }
        return ports
    }
}
