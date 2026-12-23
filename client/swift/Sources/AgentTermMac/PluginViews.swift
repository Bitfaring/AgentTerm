import AgentTermKit
import SwiftUI

/// A panel of the window: its views as tabs, and the one that is shown.
struct Panel: View {
    let model: WindowModel
    let area: Area
    let shown: PluginView

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(model.settings.views(in: area, of: model.state)) { view in
                    let isShown = view.id == shown.id
                    Button {
                        model.show(view.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: Symbols.named(view.icon)).font(.system(size: 11.5))
                            Text(view.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(isShown ? Theme.text : Theme.dim)
                        .padding(.horizontal, 8).frame(height: 26)
                        .background(isShown ? Theme.raised : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { ViewMenu(model: model, view: view) }
                }
                Spacer()
                IconButton(symbol: "xmark", label: Words.hide, font: 10) { model.hide(shown.id) }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            Theme.edge.frame(height: 1)
            PluginPage(model: model, view: shown.id)
        }
        .background(Theme.chrome)
    }
}

/// What a plugin shows, drawn as it says it.
struct PluginPage: View {
    let model: WindowModel
    let view: String

    var body: some View {
        let parts = model.state.contents[view] ?? []
        ScrollView {
            // A file can have many thousands of lines, of which a few are seen.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    PartView(model: model, view: view, part: part, main: main(parts))
                }
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// What Return does in a field of one line.
    private func main(_ parts: [Part]) -> Part.Button? {
        for case .buttons(let buttons) in parts {
            if let main = buttons.first(where: \.isMain) { return main }
        }
        return nil
    }
}

private struct PartView: View {
    private static let side: CGFloat = 14
    let model: WindowModel
    let view: String
    let part: Part
    let main: Part.Button?

    var body: some View {
        switch part {
        case .heading(let text):
            Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.faint)
                .padding(.horizontal, Self.side).padding(.top, 12).padding(.bottom, 6)
        case .text(let text, let tint):
            Text(text).foregroundStyle(tint?.color ?? Theme.text.opacity(0.86)).textSelection(.enabled)
                .padding(.horizontal, Self.side).padding(.vertical, 4)
        case .row(let row): RowView(model: model, view: view, row: row)
        case .buttons(let buttons):
            Flow {
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                    if button.isMain {
                        Button(button.title) { model.act(in: view, button) }.buttonStyle(.borderedProminent)
                    } else {
                        Button(button.title) { model.act(in: view, button) }
                    }
                }
            }
            .padding(.horizontal, Self.side).padding(.vertical, 6)
        case .input(let input): field(input)
        case .toggle(let toggle):
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(toggle.title)
                    if !toggle.detail.isEmpty {
                        Text(toggle.detail).font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                }
                Spacer()
                Toggle(
                    toggle.title,
                    isOn: Binding(get: { toggle.isOn }, set: { model.act(in: view, toggle.action, isOn: $0) })
                )
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            .padding(.horizontal, Self.side).padding(.vertical, 6)
        case .code(let lines): CodeView(lines: lines)
        }
    }

    @ViewBuilder private func field(_ input: Part.Input) -> some View {
        let text = Binding(
            get: { model.written[view]?[input.id]?.text ?? input.value },
            set: { model.write($0, in: input.id, of: view) })
        VStack(alignment: .leading, spacing: 4) {
            if input.lines > 1 {
                if !input.hint.isEmpty { Text(input.hint).font(.system(size: 12)).foregroundStyle(Theme.dim) }
                TextEditor(text: text)
                    .font(.system(size: 13)).scrollContentBackground(.hidden).padding(4)
                    .frame(height: CGFloat(min(input.lines, 20)) * 18 + 12)
                    .background(Theme.canvas, in: .rect(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge) }
            } else {
                TextField(input.hint, text: text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if let main { model.act(in: view, main) } }
            }
        }
        .padding(.horizontal, Self.side).padding(.vertical, 4)
    }
}

private struct RowView: View {
    let model: WindowModel
    let view: String
    let row: Part.Row
    @State private var isUnder = false

    var body: some View {
        let buttons = row.buttons ?? []
        HStack(spacing: 6) {
            if let isOpen = row.isOpen {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim).frame(width: 12)
            }
            if let icon = row.icon {
                Image(systemName: Symbols.named(icon)).font(.system(size: 12))
                    .foregroundStyle(row.color?.color ?? Theme.dim).frame(width: 18)
            }
            Text(row.title).foregroundStyle(Theme.text.opacity(0.9)).lineLimit(1).layoutPriority(1)
            if let detail = row.detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 0)
            if isUnder, !buttons.isEmpty {
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                    if let icon = button.icon {
                        IconButton(symbol: Symbols.named(icon), label: button.title, size: 22, font: 11) {
                            model.act(in: view, button)
                        }
                    } else {
                        Button(button.title) { model.act(in: view, button) }.controlSize(.small)
                    }
                }
            } else if let badge = row.badge {
                Text(badge).font(.system(size: 12, weight: .semibold)).foregroundStyle(row.color?.color ?? Theme.dim)
            }
        }
        .padding(.leading, 6 + CGFloat(min(row.depth, 20)) * 14).padding(.trailing, 6)
        .frame(height: 28)
        .background(
            row.isChosen ? Theme.chosen : isUnder && row.action != nil ? Theme.hover : .clear, in: .rect(cornerRadius: 4)
        )
        .contentShape(.rect)
        .onTapGesture { if let action = row.action { model.act(in: view, action) } }
        .onHover { isUnder = $0 }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.title)
        .accessibilityAddTraits(row.action == nil ? [] : .isButton)
        .accessibilityAction { if let action = row.action { model.act(in: view, action) } }
    }
}

/// Text in the terminal's font, line by line: a file, or what was changed in it.
private struct CodeView: View {
    let lines: [Part.Line]

    var body: some View {
        let last = lines.compactMap(\.number).max()
        let gutter = last.map { CGFloat(String($0).count) * 7.6 + 10 }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 12) {
                    if let gutter {
                        Text(line.number.map(String.init) ?? "").foregroundStyle(Theme.faint)
                            .frame(width: gutter, alignment: .trailing)
                    }
                    Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                        .foregroundStyle(line.kind == .heading ? Theme.blue : Theme.text.opacity(0.88))
                        .lineLimit(1)
                }
                .padding(.leading, gutter == nil ? 10 : 0)
                .frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18, alignment: .leading)
                .background(back(of: line))
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }

    private func back(of line: Part.Line) -> Color {
        switch line.kind {
        case .added: Theme.green.opacity(0.16)
        case .removed: Theme.red.opacity(0.16)
        default: .clear
        }
    }
}

/// Side by side, and on a line below when they do not fit.
private struct Flow: Layout {
    private static let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .unspecified)
        }
    }

    private func places(_ subviews: Subviews, _ room: CGFloat) -> [CGRect] {
        var (x, y, height) = (CGFloat(0), CGFloat(0), CGFloat(0))
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > room { (x, y, height) = (0, y + height + Self.gap, 0) }
            defer { (x, height) = (x + size.width + Self.gap, max(height, size.height)) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
