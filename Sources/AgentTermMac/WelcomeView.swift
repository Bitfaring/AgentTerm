import AgentTermProtocol
import SwiftUI

/// Lays its views out in a row, each as wide as it asks to be, and goes on
/// in a row below when the next does not fit; every row is centred. A view
/// is never squeezed: a label in it stays whole, on its one line (#223).
struct CenteredRows: Layout {
    var spacing: CGFloat = 10

    /// The rows for a width: which views are in each, and what each takes.
    private func rows(of subviews: Subviews, in width: CGFloat) -> [(items: [(index: Int, size: CGSize)], size: CGSize)] {
        var rows: [(items: [(index: Int, size: CGSize)], size: CGSize)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = rows.indices.last, rows[last].size.width + spacing + size.width <= width {
                rows[last].items.append((index, size))
                rows[last].size.width += spacing + size.width
                rows[last].size.height = max(rows[last].size.height, size.height)
            } else {
                // The first of a row is in it however wide: it has no row to go on to.
                rows.append(([(index, size)], size))
            }
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(of: subviews, in: proposal.width ?? .infinity)
        let height = rows.reduce(0) { $0 + $1.size.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: rows.map(\.size.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(of: subviews, in: bounds.width) {
            var x = bounds.midX - row.size.width / 2
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + row.size.height / 2), anchor: .leading, proposal: .unspecified)
                x += item.size.width + spacing
            }
            y += row.size.height + spacing
        }
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "terminal")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text(model.selectedFolder.map { ($0 as NSString).lastPathComponent } ?? "AgentTerm")
                    .font(.system(size: 22, weight: .semibold))
                Text(
                    model.selectedFolder == nil
                        ? "Add a project folder, then start an agent in it."
                        : "Start an agent in this folder."
                )
                .foregroundStyle(.secondary)
            }
            if model.selectedFolder == nil {
                Button("Add Folder…") { model.addFolder() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            // In rows, not one row: in a narrow window they do not all fit,
            // and squeezed into one their labels broke inside words (#223).
            CenteredRows(spacing: 10) {
                ForEach(model.installedAgents) { agent in
                    LaunchButton(title: agent.name, id: agent.id, large: true) { model.launch(agent) }
                }
                LaunchButton(title: "Shell", id: "shell", large: true) { model.launch(nil) }
            }
            if model.agentsLoaded && model.installedAgents.isEmpty {
                VStack(spacing: 6) {
                    Text("No agent CLI was found on \(model.macName).")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Check Again") { model.refreshAgents() }.controlSize(.small)
                }
            }
            if let error = model.lastError {
                Text(error).font(.callout).foregroundStyle(Theme.removed)
            }
        }
        .padding(40)
    }
}
