import ActivityKit
import AgentTermProtocol
import SwiftUI
import WidgetKit

/// The widgets, and the Live Activity of the agents on a Mac (#24), on the
/// lock screen and in the Dynamic Island. Touching one opens the app on the
/// session that waits.
@main
struct AgentTermLiveActivities: WidgetBundle {
    var body: some Widget {
        AgentsLiveActivity()
        AgentsWidget()
        UsageWidget()
        if #available(iOS 18.0, *) { WaitingAgentControl() }
    }
}

/// How the agents' state looks, in the Live Activity and the widgets alike.
enum AgentsLook {
    static func waits(_ state: AgentsStatus) -> Bool { state.permission + state.asking > 0 }
    static func mark(_ state: AgentsStatus) -> String { waits(state) ? AgentCard.Kind.waitingSymbol : state.failed > 0 ? "exclamationmark.octagon.fill" : "circle.dotted" }
    static func tint(_ state: AgentsStatus) -> Color { waits(state) ? .orange : state.failed > 0 ? .red : .blue }

    private static var scheme: String { Bundle.main.object(forInfoDictionaryKey: "AppLinkScheme") as? String ?? "agentterm" }
    /// Opens the app on the offer of Pro.
    static var proLink: URL? { URL(string: "\(scheme)://pro") }

    /// Opens the app, on the session that waits when one does.
    static func link(_ state: AgentsStatus, mac: String? = nil) -> URL? {
        link(session: state.firstWaiting, mac: mac)
    }

    /// Opens the app on a session, or on the list: of the Mac with this id,
    /// or else of the one the app was last on.
    static func link(session: SessionID?, mac: String?) -> URL? {
        var link = URLComponents()
        link.scheme = scheme
        link.host = "session"
        link.queryItems = [session.map { URLQueryItem(name: "id", value: "\($0)") }, mac.map { URLQueryItem(name: "mac", value: $0) }].compactMap(\.self)
        return link.url
    }

    static func tint(_ kind: AgentCard.Kind) -> Color {
        switch kind {
        case .permission, .asking: return .orange
        case .working: return .blue
        case .done: return .green
        case .stopped: return .red
        case .interrupted, .unknown: return .secondary
        }
    }
}

struct AgentsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentsActivityAttributes.self) { context in
            let state = context.state
            AgentsActivityView(state: state, mac: context.attributes.mac, isStale: context.isStale) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: mark(state)).foregroundStyle(tint(state))
                        Text("\(AgentsStatus.title) \(context.attributes.mac)").font(.headline)
                        Spacer(minLength: 0)
                        if context.isStale { Text("Not up to date").font(.caption).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 14) {
                        Count(value: state.working, label: "working", symbol: AgentCard.Kind.working.symbol, tint: .blue)
                        Count(value: state.permission, label: "permission", symbol: AgentCard.Kind.permission.symbol, tint: .orange)
                        Count(value: state.asking, label: "asking", symbol: AgentCard.Kind.asking.symbol, tint: .orange)
                        Count(value: state.done, label: "done", symbol: AgentCard.Kind.done.symbol, tint: .green)
                        if state.failed > 0 { Count(value: state.failed, label: "stopped", symbol: "exclamationmark.octagon.fill", tint: .red) }
                    }
                    if let first = state.waiting.first {
                        Text(state.waiting.count == 1 ? "\(first) waits" : "\(first) and \(state.waiting.count - 1) more wait")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding()
            }
            .widgetURL(link(state))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: mark(state)).foregroundStyle(tint(state))
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(state.summary).font(.subheadline).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.mac).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !state.waiting.isEmpty {
                        Text(state.waiting.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } compactLeading: {
                Image(systemName: mark(state)).foregroundStyle(tint(state))
            } compactTrailing: {
                Text("\(state.working + state.permission + state.asking)")
            } minimal: {
                Image(systemName: mark(state)).foregroundStyle(tint(state))
            }
            .widgetURL(link(state))
        }
        .withWatchLayout()
    }

    private func mark(_ state: AgentsStatus) -> String { AgentsLook.mark(state) }
    private func tint(_ state: AgentsStatus) -> Color { AgentsLook.tint(state) }
    private func link(_ state: AgentsStatus) -> URL? { AgentsLook.link(state) }
}

extension WidgetConfiguration {
    /// A layout of its own in the watch's Smart Stack, where the system
    /// knows of one.
    fileprivate func withWatchLayout() -> some WidgetConfiguration {
        if #available(iOS 18.0, *) { return supplementalActivityFamilies([.small]) } else { return self }
    }
}

/// The Live Activity as the iPhone has it, or a few words of it on a watch.
private struct AgentsActivityView<Full: View>: View {
    let state: AgentsStatus
    let mac: String
    let isStale: Bool
    @ViewBuilder let full: Full

    var body: some View {
        if #available(iOS 18.0, *) {
            BySize(state: state, mac: mac, isStale: isStale, full: full)
        } else {
            full
        }
    }

    @available(iOS 18.0, *)
    private struct BySize: View {
        @Environment(\.activityFamily) private var family
        let state: AgentsStatus
        let mac: String
        let isStale: Bool
        let full: Full

        var body: some View {
            if family == .small {
                HStack(spacing: 8) {
                    Image(systemName: AgentsLook.mark(state)).foregroundStyle(AgentsLook.tint(state))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.summary).font(.headline).lineLimit(2)
                        Text(isStale ? "Not up to date" : mac).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
            } else {
                full
            }
        }
    }
}

/// One kind's count, with its mark; nothing for none.
struct Count: View {
    let value: Int
    let label: String
    let symbol: String
    let tint: Color

    var body: some View {
        if value > 0 {
            Label("\(value) \(label)", systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
        }
    }
}
