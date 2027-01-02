import AgentTermProtocol
import SwiftUI

/// What an agent asks with choices, over the field for an answer of the
/// user's own (#382): which question it is of those asked together, the
/// question, and a row for each choice. One choice is sent when it is
/// touched; several are ticked, and sent together with the field's button.
struct QuestionPlace: View {
    let question: AgentQuestion
    @Binding var ticked: Set<Int>
    /// Sent, and the agent has not gone on yet.
    let isSent: Bool
    /// The keyboard is up, and takes half of the screen.
    let isTyping: Bool
    /// A phone on its side has one row for the choices.
    let isOnItsSide: Bool
    let pick: (String) -> Void
    let goBack: () -> Void
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let number = question.number, let of = question.of, !isOnItsSide {
                HStack(spacing: 5) {
                    ForEach(1...max(1, of), id: \.self) { one in
                        Capsule().fill(one <= number ? Color.orange : Palette.raised).frame(height: 4)
                    }
                }
                .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(question.place ?? ComposeWords.asks(.waitingForAnswer(question)))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("question-heading")
                Spacer(minLength: 0)
                Button(action: goBack) {
                    Label(ComposeWords.promptButton, systemImage: "arrow.uturn.backward").font(.footnote).lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("compose-prompt-button")
            }
            if isOnItsSide { inARow } else { inAList }
        }
        .disabled(isSent)
        .opacity(isSent ? 0.45 : 1)
    }

    private var words: some View {
        Text(question.text).accessibilityIdentifier("compose-question")
    }

    private var inARow: some View {
        VStack(alignment: .leading, spacing: 6) {
            words.font(.footnote).lineLimit(1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                        Button {
                            touch(index)
                        } label: {
                            if question.takesSeveral {
                                Label(choice, systemImage: ticked.contains(index) ? "checkmark.square.fill" : "square")
                            } else {
                                Text(choice)
                            }
                        }
                        .font(.footnote)
                        .lineLimit(1)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityAddTraits(ticked.contains(index) ? .isSelected : [])
                        .accessibilityIdentifier("compose-choice-\(index)")
                    }
                }
            }
        }
    }

    /// As high as it needs, up to what leaves the terminal in sight.
    private var inAList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                words.font(.headline).fixedSize(horizontal: false, vertical: true)
                if question.takesSeveral { Text(ComposeWords.pickSeveral).font(.footnote).foregroundStyle(.secondary) }
                ForEach(question.choices.indices, id: \.self) { row($0) }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, isTyping ? 130 : 330))
    }

    private func row(_ index: Int) -> some View {
        let isTicked = ticked.contains(index)
        return Button {
            touch(index)
        } label: {
            HStack(spacing: 12) {
                if question.takesSeveral {
                    Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(isTicked ? Color.orange : .secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(question.choices[index]).font(.subheadline.weight(.semibold))
                    if let detail = question.detail(ofChoice: index) { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.raised))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("compose-choice-\(index)")
    }

    private func touch(_ index: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard question.takesSeveral else { return pick(question.choices[index]) }
        ticked.formSymmetricDifference([index])
    }
}
