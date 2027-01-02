import AgentTermProtocol
import Foundation

@testable import AgentTermHost

/// What a stand-in agent runs to say something as a real one's hook does:
/// by `agenttermd hook`, the one built beside the tests.
enum HookLine {
    private final class Anchor {}

    static var tool: URL { Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("agenttermd") }

    static func saying(_ event: String, of agent: String, input: String = "{}") -> String {
        "printf '%s' \(shellQuote(input)) | \(shellQuote(tool.path)) hook \(agent) \(event)"
    }
}
