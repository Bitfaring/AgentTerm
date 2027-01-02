import AgentTermProtocol
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A picture in the message field, to go to an agent with the message.
struct PictureToSend: Identifiable, Equatable {
    let id = UUID()
    /// What is sent: drawn anew, so that nothing the camera wrote with it (the
    /// place above all) leaves the iPhone.
    let data: Data
    let thumbnail: UIImage

    static func == (one: Self, other: Self) -> Bool { one.id == other.id }

    /// Nil for what is no picture.
    nonisolated static func make(from original: Data) async -> PictureToSend? {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil), let full = drawn(source, longest: SentPicture.longestSide),
            let small = drawn(source, longest: 200), let data = jpeg(of: full)
        else { return nil }
        return PictureToSend(data: data, thumbnail: UIImage(cgImage: small))
    }

    /// Upright, and no larger than that.
    private static func drawn(_ source: CGImageSource, longest: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static let quality = 0.85

    private static func jpeg(of image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }
}

/// The words of it.
enum PictureWords {
    static let library = "Photo Library"
    static let camera = "Take Photo"
    static let paste = "Paste"
    static let unreadable = "That picture could not be read."
    static let nothingToPaste = "There is no text or picture to paste."
    static func tooMany(_ most: Int) -> String { "Up to \(most) pictures go with one message." }
    static let noAgent = "no agent runs in this session any more. Your message and pictures are kept."
    static let itAsks = "the agent asks something. Your message and pictures are kept, to send once it has its answer."
    static let left = "the session was left before the pictures were there. Send it again."
    static let lostOnTheWay = "the connection was lost on the way. Look in the terminal before you send it again."
    /// Written in the agent's own field, without the Return.
    static let notSubmitted = "The agent has your message in its field, but something changed just then, so it was not submitted. Look at the terminal."
    static func notSent(_ why: String) -> String { "Not sent: \(why)" }
    static func number(_ index: Int) -> String { "Picture \(index + 1)" }
    static let remove = "Remove"
}
