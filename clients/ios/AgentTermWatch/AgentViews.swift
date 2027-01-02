import AgentTermProtocol
import SwiftUI

struct AgentsList: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        List {
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            }
            if let agents = model.agents {
                ForEach(agents.cards) { card in
                    NavigationLink(value: card.session) { AgentRow(card: card) }
                }
                if agents.cards.isEmpty { Text("No agents are open on \(agents.mac).").font(.footnote).foregroundStyle(.secondary) }
                Text(WidgetWords.asOf(agents.at, now: Date())).font(.caption2).foregroundStyle(.secondary).listRowBackground(Color.clear)
            } else if model.problem == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .navigationTitle(model.agents?.mac ?? "AgentTerm")
        .navigationDestination(for: SessionID.self) { AgentDetail(session: $0) }
        .refreshable { model.refresh() }
    }
}

private struct AgentRow: View {
    let card: AgentCard

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: card.kind.symbol).foregroundStyle(WatchPalette.color(card.kind)).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.name).font(.headline).lineLimit(2)
                // The folder too, where there is room for all of it.
                ViewThatFits(in: .horizontal) {
                    Text("\(card.doing) · \(card.folder)").lineLimit(1)
                    Text(card.doing).lineLimit(1)
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AgentDetail: View {
    let session: SessionID
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss

    private var card: AgentCard? { model.agents?.cards.first { $0.session == session } }

    var body: some View {
        ScrollView {
            if let card {
                VStack(alignment: .leading, spacing: 10) {
                    Label(card.doing, systemImage: card.kind.symbol).font(.caption).foregroundStyle(WatchPalette.color(card.kind))
                    Text(card.name).font(.headline)
                    if let words = card.words {
                        // A command as the terminal has it, whole.
                        Text(words).font(card.kind == .permission ? .system(.footnote, design: .monospaced) : .footnote)
                    }
                    if let problem = model.problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
                    answers(to: card)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .scenePadding(.horizontal)
                .disabled(model.sending != nil)
                .overlay { if model.sending == session { ProgressView() } }
            } else {
                Text(PushWords.sessionEnded).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func answers(to card: AgentCard) -> some View {
        ForEach(card.choices, id: \.self) { choice in
            Button {
                send(choice, to: card)
            } label: {
                Text(choice).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(card.kind != .permission ? WatchPalette.tint : choice == PermissionChoice.deny.rawValue ? .red : .green)
        }
        if card.takesAReply {
            TextFieldLink(prompt: Text("Message")) {
                Label(card.kind != .asking ? "Next Instruction" : "Reply", systemImage: "mic.fill").frame(maxWidth: .infinity)
            } onSubmit: {
                send($0, to: card)
            }
        }
        if card.kind == .permission, card.choices.isEmpty {
            Text(AgentErrand.Failure.needsAChoice([]).words).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func send(_ text: String, to card: AgentCard) {
        model.answer(card, with: text) { sent in
            WKInterfaceDevice.current().play(sent ? .success : .failure)
            if sent { dismiss() }
        }
    }
}
