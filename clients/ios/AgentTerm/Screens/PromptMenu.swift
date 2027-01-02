import AgentTermProtocol
import PhotosUI
import SwiftUI

/// The + beside the message field: what can be put in it that is not typed.
/// Nothing is sent by it.
struct PromptMenu: View {
    @EnvironmentObject private var model: PhoneModel
    /// Smaller, on a phone on its side.
    var isSmall = false
    /// How many more pictures the message takes; nil where there are none to
    /// send: in a shell, and in an answer.
    let picturesLeft: Int?
    /// Why this computer takes no pictures; nil when it does.
    let noPictures: String?
    /// Gives the field what was picked.
    let add: (String) -> Void
    let addPictures: ([Data]) -> Void
    let say: (String) -> Void
    @State private var shows: PromptKind?
    @State private var picksPhotos = false
    @State private var takesPhoto = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            if let picturesLeft {
                Group {
                    pictureButton(PictureWords.library, "photo.on.rectangle") { picksPhotos = true }
                    if CameraPicker.isThere { pictureButton(PictureWords.camera, "camera") { takesPhoto = true } }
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
        // Out of the app's own hands: it is given the pictures picked, and
        // asks for no leave to see the others.
        .photosPicker(isPresented: $picksPhotos, selection: $photos, maxSelectionCount: max(1, picturesLeft ?? 1), selectionBehavior: .ordered, matching: .images)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            Task {
                var found: [Data] = []
                for item in picked { if let data = try? await item.loadTransferable(type: Data.self) { found.append(data) } }
                if found.count < picked.count { say(PictureWords.unreadable) }
                addPictures(found)
            }
        }
        .fullScreenCover(isPresented: $takesPhoto) { CameraPicker { addPictures([$0]) }.ignoresSafeArea() }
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
        if board.hasImages, let picturesLeft {
            if let noPictures { return say(noPictures) }
            guard picturesLeft > 0 else { return say(PictureWords.tooMany(SentPicture.mostAtOnce)) }
            let found = (board.images ?? []).prefix(picturesLeft).compactMap { $0.pngData() }
            return found.isEmpty ? say(PictureWords.unreadable) : addPictures(Array(found))
        }
        if let text = board.string, !text.isEmpty { add(text) } else { say(PictureWords.nothingToPaste) }
    }
}
