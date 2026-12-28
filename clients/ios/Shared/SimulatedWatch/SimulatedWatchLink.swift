#if DEBUG && targetEnvironment(simulator)
import Foundation
import Network

/// WatchConnectivity's stand-in between two simulators, for the tests and the
/// store's pictures: the iPhone's iOS 27 simulator has no `appconduitd`,
/// without which its session never activates and no message reaches the app.
/// Only when `AGENTTERM_WATCH_PORT` says so; no build for a device has it.
///
/// One question a connection, on this Mac's loopback: the question, then the
/// end of what is sent, then the answer the same way.
enum SimulatedWatchLink {
    private static let queue = DispatchQueue(label: "agentterm.watch.simulated")
    private static var listener: NWListener?

    static var isOn: Bool { port != nil }
    private static var port: NWEndpoint.Port? { ProcessInfo.processInfo.environment["AGENTTERM_WATCH_PORT"].flatMap { NWEndpoint.Port($0) } }

    /// The iPhone's end.
    static func serve(_ answer: @escaping (Data) async -> Data) {
        guard let port, listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                Task {
                    guard let question = try? await whole(from: connection) else { return connection.cancel() }
                    try? await send(await answer(question), over: connection)
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("AgentTerm: the simulated watch link did not start (\(error.localizedDescription))")
        }
    }

    /// The watch's end.
    static func ask(_ question: Data) async throws -> Data {
        guard let port else { throw CancellationError() }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { connection.cancel() }
        connection.stateUpdateHandler = { state in
            // Refused: a connection would wait for as long as it takes.
            if case .waiting = state { connection.cancel() }
        }
        connection.start(queue: queue)
        try await send(question, over: connection)
        return try await whole(from: connection)
    }

    private static func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (told: CheckedContinuation<Void, Error>) in
            connection.send(
                content: data, contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { error in
                    if let error { told.resume(throwing: error) } else { told.resume() }
                })
        }
    }

    private static func whole(from connection: NWConnection) async throws -> Data {
        var all = Data()
        while true {
            let (piece, isLast): (Data?, Bool) = try await withCheckedThrowingContinuation { told in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { piece, _, isLast, error in
                    if let error { told.resume(throwing: error) } else { told.resume(returning: (piece, isLast)) }
                }
            }
            all += piece ?? Data()
            if isLast { return all }
        }
    }
}
#endif
