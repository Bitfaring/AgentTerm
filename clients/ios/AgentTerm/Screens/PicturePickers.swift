import AgentTermProtocol
import PhotosUI
import SwiftUI

/// The pictures in the message field, over it: what goes with the message,
/// and a way to take each out again.
struct PictureStrip: View {
    let pictures: [PictureToSend]
    /// On their way to the computer.
    let areGoing: Bool
    /// On its side, a phone has no height to spare.
    var isSmall = false
    let remove: (PictureToSend) -> Void

    private var side: CGFloat { isSmall ? 34 : 56 }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(pictures.enumerated()), id: \.element.id) { index, picture in
                    Image(uiImage: picture.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline) }
                        .opacity(areGoing ? 0.45 : 1)
                        .overlay { if areGoing { ProgressView().controlSize(.small) } }
                        .accessibilityLabel(PictureWords.number(index))
                        .accessibilityIdentifier("compose-picture-\(index)")
                        .overlay(alignment: .topTrailing) {
                            if !areGoing {
                                Button {
                                    remove(picture)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.75))
                                        .font(.system(size: 18))
                                        // A finger's size, most of it over the picture.
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .offset(x: 10, y: -10)
                                .accessibilityLabel("\(PictureWords.remove) \(PictureWords.number(index))")
                                .accessibilityIdentifier("compose-picture-remove-\(index)")
                            }
                        }
                }
            }
            .padding(.top, 8)
            .padding(.trailing, 10)
        }
    }
}

/// The camera, for one picture.
struct CameraPicker: UIViewControllerRepresentable {
    static var isThere: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    let took: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) { parent.took(data) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
