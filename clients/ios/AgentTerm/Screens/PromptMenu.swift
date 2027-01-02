import AgentTermProtocol
import SwiftUI

/// The + beside the message field: what can be put in it that is not typed.
/// Nothing is sent by it.
struct PromptMenu: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var pictures: PictureMessages
    let session: SessionID
    /// Smaller, on a phone on its side.
    var isSmall = false
    /// Not in a shell, nor in an answer.
    let takesPictures: Bool
    /// Why this computer takes no pictures; nil when it does.
    let noPictures: String?
    /// Gives the field what was picked.
    let add: (String) -> Void
    @State private var shows: PromptKind?

    private var picturesLeft: Int { SentPicture.mostAtOnce - pictures.of(session).count }

    var body: some View {
        Menu {
            if takesPictures {
                Group {
                    pictureButton(PictureWords.library, "photo.on.rectangle") { pictures.source = .library }
                    if CameraPicker.isThere { pictureButton(PictureWords.camera, "camera") { pictures.source = .camera } }
                }
                .disabled(noPictures != nil || picturesLeft == 0)
            }
            Button(action: paste) { Label(PictureWords.paste, systemImage: "doc.on.clipboard") }
            Divider()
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

    /// With what stands in its way under it.
    private func pictureButton(_ name: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
            Text(name)
            if let why = noPictures ?? (picturesLeft == 0 ? PictureWords.tooMany(SentPicture.mostAtOnce) : nil) { Text(why) }
        }
    }

    /// A picture where one can be sent, else text. iOS asks the user first
    /// when it comes from another app.
    private func paste() {
        let board = UIPasteboard.general
        if board.hasImages, takesPictures {
            if let noPictures { return pictures.say(noPictures, of: session) }
            guard picturesLeft > 0 else { return pictures.say(PictureWords.tooMany(SentPicture.mostAtOnce), of: session) }
            let found = (board.images ?? []).prefix(picturesLeft).compactMap { $0.pngData() }
            return found.isEmpty ? pictures.say(PictureWords.unreadable, of: session) : pictures.add(Array(found), to: session)
        }
        if let text = board.string, !text.isEmpty { add(text) } else { pictures.say(PictureWords.nothingToPaste, of: session) }
    }
}
