import SwiftUI

/// The + beside the message field: what can be put in it that is not typed.
struct PromptMenu: View {
    @EnvironmentObject private var model: PhoneModel
    /// Smaller, on a phone on its side.
    var isSmall = false
    /// Gives the field what was picked. Nothing is sent.
    let add: (String) -> Void
    @State private var shows: PromptKind?

    var body: some View {
        Menu {
            Button {
                shows = .saved
            } label: {
                Label(PromptWords.openSaved, systemImage: "bookmark")
            }
            Button {
                shows = .recent
            } label: {
                Label(PromptWords.openRecent, systemImage: "clock")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: isSmall ? 15 : 17, weight: .semibold))
                .frame(width: isSmall ? 30 : 36, height: isSmall ? 30 : 36)
                .background(Circle().fill(Palette.raised))
                .contentShape(Circle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(PromptWords.add)
        .accessibilityIdentifier("compose-add")
        .sheet(item: $shows) { kind in
            NavigationStack { PromptsScreen(prompts: model.prompts, kind: kind, pick: add) }
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
                .tint(Palette.tint)
        }
    }
}
