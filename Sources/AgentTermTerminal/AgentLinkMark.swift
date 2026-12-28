import AgentTermProtocol
import SwiftUI

/// The mark of an agent's session that says whether its hooks talk to the
/// host (#129): connected, missing, or not known yet. Touched or clicked,
/// it says what to do; the same on the Mac and the iPhone (principle 9).
public struct AgentLinkMark: View {
    let link: AgentLink
    /// The agent typed by hand in a shell, by name, when it is one.
    let typed: String?
    /// Smaller, for a phone.
    let compact: Bool
    @State private var shown = false

    public init(link: AgentLink, typed: String? = nil, compact: Bool = false) {
        self.link = link
        self.typed = typed
        self.compact = compact
    }

    private var symbol: String {
        if link.isWhole { return "link.circle.fill" }
        if link.isMissing { return "exclamationmark.circle.fill" }
        return "circle.dotted"
    }

    private var color: Color {
        if link.isWhole { return .green }
        if link.isMissing { return .orange }
        return .secondary
    }

    public var body: some View {
        Button {
            shown = true
        } label: {
            Image(systemName: symbol)
                .font(.system(size: compact ? 13 : 13.5, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, compact ? 10 : 12)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $shown) {
            AgentLinkDetails(link: link, typed: typed)
                #if os(iOS)
            .presentationCompactAdaptation(.popover)
                #endif
        }
        .accessibilityLabel(AgentLinkWords.summary(link))
        .accessibilityValue(([typed.map(AgentLinkWords.typed), AgentLinkWords.hooks(link.hooks)] + [link.isMissing ? AgentLinkWords.fix : nil]).compactMap { $0 }.joined(separator: " "))
        .accessibilityIdentifier("agent-link")
    }
}

/// What the mark says when it is pressed.
public struct AgentLinkDetails: View {
    let link: AgentLink
    let typed: String?

    public init(link: AgentLink, typed: String? = nil) {
        self.link = link
        self.typed = typed
    }

    /// The hooks' look (#172): a green check when they are heard, a red
    /// cross when they are missing, a spinner while it is checked.
    @ViewBuilder
    private var mark: some View {
        switch link.hooks {
        case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case false?: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case nil: ProgressView().controlSize(.small)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AgentLinkWords.summary(link)).font(.headline)
            if let typed { Text(AgentLinkWords.typed(typed)).font(.callout).foregroundStyle(.secondary) }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                mark.frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(AgentLinkWords.hooksRow).font(.callout.weight(.semibold))
                        Spacer(minLength: 8)
                        Text(AgentLinkWords.hooksStatus(link.hooks)).font(.callout).foregroundStyle(.secondary)
                    }
                    if link.isMissing {
                        Text(AgentLinkWords.hooks(false)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("agent-link-hooks")
            if link.isMissing { Text(AgentLinkWords.fix).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding()
        .frame(width: 320, alignment: .leading)
    }
}
