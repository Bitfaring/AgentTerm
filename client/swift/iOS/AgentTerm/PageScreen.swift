import AgentTermKit
import SwiftUI

/// What a plugin shows, drawn as it says it. On a phone each view is a page.
struct PageScreen: View {
    let model: PhoneModel
    let view: String
    @State private var asked: Part.Button?

    var body: some View {
        let parts = model.state.contents[view] ?? []
        ScrollView {
            // A file can have many thousands of lines, of which a few are seen.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in show(part) }
            }
            .padding(.vertical, 8)
            .readable()
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .canvas()
        .navigationTitle(model.state.views.first { $0.id == view }?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            asked?.ask ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
            titleVisibility: .visible, presenting: asked
        ) { button in
            Button(button.title) { model.act(in: view, button.action) }
            Button(Words.cancel, role: .cancel) {}
        }
    }

    private func act(_ button: Part.Button) {
        if button.ask == nil { model.act(in: view, button.action) } else { asked = button }
    }

    @ViewBuilder private func show(_ part: Part) -> some View {
        switch part {
        case .heading(let text):
            Text(text).font(.footnote.weight(.semibold)).foregroundStyle(Theme.dim)
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)
        case .text(let text, let tint):
            Text(text).foregroundStyle(tint?.color ?? Theme.text).textSelection(.enabled)
                .padding(.horizontal, 16).padding(.vertical, 6)
        case .row(let row): line(row)
        case .buttons(let buttons):
            Flow {
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                    if button.isMain {
                        Button(button.title) { act(button) }.buttonStyle(.borderedProminent).tint(Theme.main)
                    } else {
                        Button(button.title) { act(button) }.buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        case .input(let input):
            let text = Binding(
                get: { model.written.text(input.id, of: view) ?? input.value },
                set: { model.write($0, in: input.id, of: view) })
            TextField(input.hint, text: text, axis: input.lines > 1 ? .vertical : .horizontal)
                .lineLimit(input.lines > 1 ? min(input.lines, 4)...12 : 1...1)
                .padding(12).background(Theme.panel, in: .rect(cornerRadius: 10))
                .padding(.horizontal, 16).padding(.vertical, 6)
        case .toggle(let toggle):
            Toggle(isOn: Binding(get: { toggle.isOn }, set: { model.act(in: view, toggle.action, isOn: $0) })) {
                Text(toggle.title)
                if !toggle.detail.isEmpty { Text(toggle.detail).font(.footnote).foregroundStyle(Theme.dim) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        case .code(let lines): CodeView(lines: lines)
        }
    }

    private func line(_ row: Part.Row) -> some View {
        HStack(spacing: 8) {
            if let isOpen = row.isOpen {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.dim).frame(width: 14)
            }
            if let icon = row.icon {
                Image(systemName: Symbols.named(icon)).foregroundStyle(row.color?.color ?? Theme.dim).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).lineLimit(2)
                if let detail = row.detail {
                    Text(detail).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
            if let badge = row.badge {
                Text(badge).font(.footnote.weight(.semibold)).foregroundStyle(row.color?.color ?? Theme.dim)
            }
            // There is no pointer to show them under.
            if let buttons = row.buttons, !buttons.isEmpty {
                Menu(Words.more, systemImage: "ellipsis") {
                    ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                        Button(button.title, systemImage: Symbols.named(button.icon ?? "")) { act(button) }
                    }
                }
                .labelStyle(.iconOnly).frame(width: 40, height: 40)
            }
        }
        .padding(.leading, 16 + CGFloat(min(row.depth, 12)) * 16).padding(.trailing, 8)
        .frame(minHeight: 46)
        .background(row.isChosen ? Theme.chosen : .clear)
        .contentShape(.rect)
        .onTapGesture { if let action = row.action { model.act(in: view, action) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.title)
        .accessibilityAddTraits(row.action == nil ? [] : .isButton)
        .accessibilityAction { if let action = row.action { model.act(in: view, action) } }
    }
}
