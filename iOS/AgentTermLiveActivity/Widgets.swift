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
        ], sessions: [.init(1, "website", .permission), .init(2, "mobile app", .working), .init(3, "docs", .working), .init(4, "api", .done)], at: Date())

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
            content(snapshot, snapshot.agents).widgetURL(AgentsLook.link(snapshot.agents, mac: snapshot.macID))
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
        default:
            SessionList(snapshot: snapshot, now: entry.date, isWide: family == .systemMedium)
        }
    }
}

/// The sessions on the home screen, a row for each: its mark, its name and
/// what it does. As many as fit, and how many more there are.
private struct SessionList: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let isWide: Bool

    private var all: [WidgetSnapshot.Row] { snapshot.sessions ?? [] }
    private var asOf: some View {
        Text(WidgetWords.asOf(snapshot.at, now: now)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isWide ? 7 : 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(snapshot.mac).font(.headline).lineLimit(1)
                if isWide {
                    Spacer(minLength: 8)
                    asOf
                }
            }
            // All the height there is goes to the list: a spacer beside it
            // would be offered half of it, and rows that fit left out.
            Group {
                if all.isEmpty {
                    // Nothing runs, or an earlier release kept no list.
                    Text(snapshot.agents.summary).font(.caption).foregroundStyle(.secondary)
                } else {
                    ViewThatFits(in: .vertical) {
                        if !isWide { rows(all.count, inTwoLines: true) }
                        ForEach(Array(stride(from: min(all.count, 6), through: 1, by: -1)), id: \.self) { rows($0, inTwoLines: false) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !isWide { asOf }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rows(_ most: Int, inTwoLines: Bool) -> some View {
        VStack(alignment: .leading, spacing: isWide ? 5 : 3) {
            ForEach(snapshot.rows(most: most)) { row in
                // Only the wide one has places to touch; the small one is
                // one place, which opens the session that waits.
                if isWide, let link = AgentsLook.link(session: row.session, mac: snapshot.macID) {
                    Link(destination: link) { SessionRow(row: row, showsState: true, inTwoLines: false) }
                } else {
                    SessionRow(row: row, showsState: inTwoLines, inTwoLines: inTwoLines)
                }
            }
            if all.count > most { Text(WidgetWords.more(all.count - most)).font(.caption2).foregroundStyle(.secondary) }
            Count(value: snapshot.agents.failed, label: "stopped", symbol: "exclamationmark.octagon.fill", tint: .red)
        }
    }
}

private struct SessionRow: View {
    let row: WidgetSnapshot.Row
    let showsState: Bool
    let inTwoLines: Bool

    private var tint: Color { AgentsLook.tint(row.kind) }
    private var name: some View { Text(row.name).fontWeight(.medium).foregroundStyle(Color.primary).lineLimit(1) }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: row.kind.symbol).foregroundStyle(tint).frame(width: 16)
            if inTwoLines {
                VStack(alignment: .leading, spacing: 0) {
                    name
                    Text(row.doing).font(.caption2).foregroundStyle(tint).lineLimit(1)
                }
            } else {
                name
                if showsState {
                    Spacer(minLength: 8)
                    Text(row.doing).foregroundStyle(tint).lineLimit(1).layoutPriority(1)
                }
            }
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(row.doing)")
    }
}

private struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        if entry.snapshot?.needsPro == true {
            Locked()
        } else if let snapshot = entry.snapshot {
            content(snapshot).widgetURL(AgentsLook.link(AgentsStatus(), mac: snapshot.macID))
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
