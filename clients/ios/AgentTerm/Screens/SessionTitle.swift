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

    /// What the line under the name says, the whole of it first and then
    /// with less: what is left and what the agent does are never cut.
    private var lines: [String] {
        func says(_ words: String?) -> String? { words.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        let doing = says(info?.doing), briefly = says(info?.doing(briefly: true)), state = says(info?.state?.name)
        // "Stopped" of "Stopped: limit reached".
        let word = state?.split(separator: ":").first.map(String.init)
        let parts = [[link.name, doing, left], [link.name, briefly, left], [briefly, left], [state, left], [word, left], [left ?? state ?? link.name]]
        return parts.map { $0.compactMap { $0 }.joined(separator: " · ") }.reduce(into: []) { lines, line in
            if !line.isEmpty, !lines.contains(line) { lines.append(line) }
        }
    }

    var body: some View {
        VStack(spacing: 1) {
            Text(info?.displayName ?? "Session").font(.headline).lineLimit(1)
            // Never cut, not even while the bar changes its size: iOS 27 moves
            // a title that is cut, and went on with one that no longer was.
            ViewThatFits(in: .horizontal) { ForEach(lines, id: \.self) { Text($0).fixedSize() } }
                .monospacedDigit()
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session-title")
    }
}
