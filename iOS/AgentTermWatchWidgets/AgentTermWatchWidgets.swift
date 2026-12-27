import AgentTermProtocol
import SwiftUI
import WidgetKit

/// The complication: how many agents wait, or work, as the watch was last
/// told by its iPhone.
@main
struct AgentsComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchStore.kind, provider: Provider()) { entry in
            AgentsComplicationView(agents: entry.agents).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName(WidgetWords.agentsName)
        .description(WidgetWords.agentsAbout)
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

private struct Entry: TimelineEntry {
    let date: Date
    let agents: WatchAgents?
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: Date(), agents: nil) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: Date(), agents: WatchStore.load())) }
    /// Nothing changes by itself: the app reloads it when the iPhone tells.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: Date(), agents: WatchStore.load())], policy: .never))
    }
}

private struct AgentsComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let agents: WatchAgents?

    private var waiting: Int { agents?.waiting ?? 0 }
    private var working: Int { agents?.working ?? 0 }
    private var symbol: String { (waiting > 0 ? AgentCard.Kind.permission : working > 0 ? .working : .unknown).symbol }
    private var summary: String { waiting > 0 ? "\(waiting) waiting" : working > 0 ? "\(working) working" : "No agent waits" }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(summary, systemImage: symbol)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(agents?.mac ?? "AgentTerm", systemImage: symbol).font(.headline).lineLimit(1)
                Text(summary).font(.caption)
                if let first = agents?.cards.first, first.kind.isWaiting { Text(first.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.caption)
                    if waiting + working > 0 { Text("\(waiting > 0 ? waiting : working)").font(.title3.weight(.semibold)) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary)
        }
    }
}
