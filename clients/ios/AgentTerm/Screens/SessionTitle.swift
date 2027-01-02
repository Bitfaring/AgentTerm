import AgentTermProtocol
import SwiftUI

/// A session's name over its terminal, and under it its computer, what its
/// agent is doing when that is known (#3), and, while the usage band has
/// gone for the keyboard, what is left.
struct SessionTitle: View {
    @ObservedObject var link: MacLink
    let session: SessionID
    let saysWhatIsLeft: Bool

    private var info: SessionInfo? { link.session(session) }

    private var left: String? {
        guard saysWhatIsLeft, let info, let agent = info.agent ?? info.typedAgent else { return nil }
        return AccountUsage.leastLeft(link.accountUsage[agent], recorded: info.usage)
    }

    private var doing: String? { info?.state.map { $0.name.prefix(1).uppercased() + $0.name.dropFirst() } }

    var body: some View {
        VStack(spacing: 1) {
            Text(info?.displayName ?? "Session").font(.headline).lineLimit(1)
            // Short of room, the computer's name is cut and not the rest.
            HStack(spacing: 0) {
                Text(link.name)
                let rest = [doing, left].compactMap { $0 }
                if !rest.isEmpty { Text(" · " + rest.joined(separator: " · ")).monospacedDigit().layoutPriority(1) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session-title")
    }
}
