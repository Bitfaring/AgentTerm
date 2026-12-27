import AgentTermProtocol
import SwiftUI
import WidgetKit

/// The home screen and lock screen widgets: what the agents on the Mac do,
/// and what is left of their accounts, as the app last had them.
struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    /// What the gallery and an unfilled place show.
    private static let example = WidgetSnapshot(
        macID: "", mac: "Mac", agents: AgentsStatus(working: 2, permission: 1, done: 1, waiting: ["website"], doneNames: ["api"]),
        accounts: [
            .init(
                name: "Claude Code",
                usage: AccountUsage(
                    agent: "claude", showsRemaining: false,
                    groups: [
                        AccountUsageGroup(limits: [
                            AccountLimit(id: "5h", title: "5h limit", shortTitle: "5h", usedPercent: 42), AccountLimit(id: "week", title: "Week", shortTitle: "Week", usedPercent: 18),
                        ])
                    ])),
            .init(
                name: "Codex",
                usage: AccountUsage(agent: "codex", groups: [AccountUsageGroup(limits: [AccountLimit(id: "5h", title: "5h limit", shortTitle: "5h", usedPercent: 25)])])),
        ], workingNames: ["mobile app", "docs"], at: Date())

    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: Date(), snapshot: Self.example) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: Date(), snapshot: context.isPreview ? Self.example : WidgetStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetStore.load()
        let now = Date()
        // Nothing to ask for later: the app asks for a new timeline when it
        // has something new.
        completion(Timeline(entries: (snapshot?.moments(from: now) ?? [now]).map { SnapshotEntry(date: $0, snapshot: snapshot) }, policy: .never))
    }
}

struct AgentsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStore.agentsKind, provider: SnapshotProvider()) { entry in
            AgentsWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName(WidgetWords.agentsName)
        .description(WidgetWords.agentsAbout)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct UsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStore.usageKind, provider: SnapshotProvider()) { entry in
            UsageWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName(WidgetWords.usageName)
        .description(WidgetWords.usageAbout)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct AgentsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        if entry.snapshot?.needsPro == true {
            Locked()
        } else if let snapshot = entry.snapshot {
            content(snapshot, snapshot.agents).widgetURL(AgentsLook.link(snapshot.agents))
        } else {
            NothingYet()
        }
    }

    @ViewBuilder
    private func content(_ snapshot: WidgetSnapshot, _ agents: AgentsStatus) -> some View {
        switch family {
        case .accessoryInline:
            Label(agents.summary, systemImage: AgentsLook.mark(agents))
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: AgentsLook.mark(agents)).font(.caption)
                    Text("\(AgentsLook.waits(agents) ? agents.permission + agents.asking : agents.working)").font(.title3.weight(.semibold))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(agents.summary)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(snapshot.mac, systemImage: AgentsLook.mark(agents)).font(.headline).lineLimit(1)
                Text(agents.summary).font(.caption).lineLimit(1)
                Text(WidgetWords.asOf(snapshot.at, now: entry.date)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                counts(snapshot, agents)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(snapshot.names(most: 5).enumerated()), id: \.offset) { _, name in NameRow(name: name) }
                }
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            counts(snapshot, agents, names: 3)
        }
    }

    /// `names`: how many sessions are named under the counts, where the
    /// widget has no column of its own for them; fewer where fewer fit.
    private func counts(_ snapshot: WidgetSnapshot, _ agents: AgentsStatus, names: Int = 0) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(snapshot.mac).font(.headline).lineLimit(1)
            if agents == AgentsStatus() { Text(agents.summary).font(.caption).foregroundStyle(.secondary) }
            Count(value: agents.permission, label: "permission", symbol: "lock.fill", tint: .orange)
            Count(value: agents.asking, label: "asking", symbol: "questionmark.bubble.fill", tint: .orange)
            Count(value: agents.working, label: "working", symbol: "circle.dotted", tint: .blue)
            Count(value: agents.done, label: "done", symbol: "checkmark.circle.fill", tint: .green)
            Count(value: agents.failed, label: "stopped", symbol: "exclamationmark.octagon.fill", tint: .red)
            if names > 0 {
                ViewThatFits(in: .vertical) {
                    ForEach(Array(stride(from: names, through: 0, by: -1)), id: \.self) { most in
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(snapshot.names(most: most).enumerated()), id: \.offset) { _, name in NameRow(name: name) }
                        }
                    }
                }
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(WidgetWords.asOf(snapshot.at, now: entry.date)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A session by its name, marked by what it does.
private struct NameRow: View {
    let name: WidgetSnapshot.Name

    var body: some View {
        switch name.kind {
        case .waiting: Label(name.name, systemImage: "hand.raised.fill").foregroundStyle(.orange)
        case .working: Label(name.name, systemImage: "circle.dotted").foregroundStyle(.blue)
        case .done: Label(name.name, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

private struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        if entry.snapshot?.needsPro == true {
            Locked()
        } else if let snapshot = entry.snapshot {
            content(snapshot).widgetURL(AgentsLook.link(AgentsStatus()))
        } else {
            NothingYet()
        }
    }

    @ViewBuilder
    private func content(_ snapshot: WidgetSnapshot) -> some View {
        switch family {
        case .accessoryCircular:
            if let limit = snapshot.tightest(at: entry.date) {
                Gauge(value: min(100, max(0, limit.usedPercent)), in: 0...100) {
                    Text(limit.title)
                } currentValueLabel: {
                    Text("\(Int(limit.usedPercent.rounded()))")
                }
                .gaugeStyle(.accessoryCircular)
                .accessibilityLabel("\(limit.agent), \(limit.title), \(Int(limit.usedPercent.rounded()))% used")
            } else {
                Image(systemName: "gauge.with.dots.needle.0percent")
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                ForEach(snapshot.limits(at: entry.date, each: 1).prefix(2)) { limit in
                    HStack {
                        Text("\(limit.agent) \(limit.title)").lineLimit(1)
                        Spacer(minLength: 4)
                        Text(limit.text).layoutPriority(1)
                    }
                    .font(.caption)
                }
                Text(WidgetWords.asOf(snapshot.at, now: entry.date)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            let limits = Array(snapshot.limits(at: entry.date, each: family == .systemSmall ? 1 : 2).prefix(family == .systemSmall ? 3 : 4))
            VStack(alignment: .leading, spacing: family == .systemSmall ? 7 : 6) {
                if limits.isEmpty { Text(WidgetWords.noUsage).font(.caption).foregroundStyle(.secondary) }
                ForEach(limits) { row($0) }
                Spacer(minLength: 0)
                Text(WidgetWords.asOf(snapshot.at, now: entry.date)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func row(_ limit: WidgetSnapshot.Limit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(family == .systemSmall ? limit.agent : "\(limit.agent) · \(limit.title)").fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 2)
                if family != .systemSmall, !limit.hasReset, let resetsAt = limit.resetsAt {
                    Text("resets \(resetsAt.formatted(Calendar.current.isDate(resetsAt, inSameDayAs: entry.date) ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()))")
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Text(limit.text).monospacedDigit().lineLimit(1).layoutPriority(1)
            }
            .font(.caption2)
            ProgressView(value: limit.filledPercent, total: 100)
                .tint(limit.usedPercent >= 90 ? .red : limit.usedPercent >= 70 ? .orange : .blue)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Without Pro: says so, and opens the offer.
private struct Locked: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .accessoryCircular {
                Image(systemName: "lock.fill").accessibilityLabel(ProPlan.locked)
            } else {
                Label(ProPlan.locked, systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
            }
        }
        .widgetURL(AgentsLook.proLink)
    }
}

private struct NothingYet: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCircular {
            Image(systemName: "terminal").accessibilityLabel(WidgetWords.nothingYet)
        } else {
            Text(WidgetWords.nothingYet).font(.caption).foregroundStyle(.secondary)
        }
    }
}
