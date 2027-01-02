import Foundation
import Network

/// Why a computer was not reached, in words: what the system says of it
/// ("The operation couldn’t be completed. (Network.NWError error 61…)") tells
/// its user nothing.
enum ConnectionReason {
    static func words(for error: NWError) -> String {
        guard case .posix(let code) = error else { return ended(error.localizedDescription) }
        switch code {
        case .ECONNREFUSED: return "The computer is there, but AgentTerm does not answer on it."
        case .ETIMEDOUT, .EHOSTDOWN, .EHOSTUNREACH: return "The computer does not answer."
        case .ENETDOWN, .ENETUNREACH: return "This device is not on a network that leads there."
        case .ECONNRESET, .ECONNABORTED, .ENOTCONN, .EPIPE: return "The connection was lost."
        default: return ended(error.localizedDescription)
        }
    }

    /// A sentence: others follow it.
    private static func ended(_ words: String) -> String { words.last?.isPunctuation == true && words.last != ")" ? words : words + "." }
}
