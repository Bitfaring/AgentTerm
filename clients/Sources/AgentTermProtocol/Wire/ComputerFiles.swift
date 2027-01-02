import Foundation

/// A file on the computer as a device asked to read it: what is in it, or why
/// it is not shown.
public struct FileRead: Codable, Equatable, Sendable {
    /// The whole path, once it is known which file was meant.
    public var path: String
    /// Nil when it is not shown; `problem` says why.
    public var data: Data?
    public var modifiedAt: Date?
    public var problem: String?

    public init(path: String, data: Data? = nil, modifiedAt: Date? = nil, problem: String? = nil) {
        self.path = path
        self.data = data
        self.modifiedAt = modifiedAt
        self.problem = problem
    }
}

/// What a device can read of a computer's files: Markdown and pictures.
public enum ReadableFile: Equatable, Sendable {
    case markdown, picture

    private static let pictures: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg"]

    public init?(path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "md", "markdown": self = .markdown
        case let ending where Self.pictures.contains(ending): self = .picture
        default: return nil
        }
    }

    /// The largest that is sent, in bytes.
    public var most: Int { self == .markdown ? 2 * 1024 * 1024 : 20 * 1024 * 1024 }
}

/// A picture a device sends for an agent: small enough for a phone's network
/// and as large as an agent looks at.
public enum SentPicture {
    /// The longer side, in pixels, a device makes it no larger than.
    public static let longestSide = 2_048
    /// The largest a host takes, in bytes.
    public static let most = 10 * 1024 * 1024
    /// How many go with one message.
    public static let mostAtOnce = 5
    /// The agents read the file before they take the Return.
    public static let pause = 0.5

    /// What is typed to an agent for a picture the computer keeps at `path`:
    /// pasted by itself, as a file dropped on a terminal is, and a space
    /// before what follows. Claude Code and Copilot CLI make it a picture of
    /// the message; Codex and Antigravity open the file (tried 2027-01-03).
    public static func typed(_ path: String, bracketedPaste: Bool) -> String {
        bracketedPaste ? SentText.pasteStart + path + SentText.pasteEnd + " " : path + " "
    }

    /// The ending its first bytes ask for; nil for what is no picture that
    /// every agent reads.
    public static func fileExtension(of data: Data) -> String? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        return nil
    }
}

/// The words of both, the same from every host and in every app.
public enum FileWords {
    /// The same from every host, whatever its language, in the units the
    /// limits are set in. Rounded up: just over 2 MB is not "2 MB".
    public static func size(_ bytes: Int) -> String {
        let kilo = 1_024, mega = kilo * kilo
        guard bytes >= mega else { return "\((bytes + kilo - 1) / kilo) KB" }
        let tenths = (bytes * 10 + mega - 1) / mega
        return tenths % 10 == 0 ? "\(tenths / 10) MB" : "\(tenths / 10).\(tenths % 10) MB"
    }
    public static func olderComputer(_ name: String) -> String { "Update AgentTerm on \(name) to send it pictures, read its files and open its web pages." }
    public static func notConnected(_ name: String) -> String { "\(name) is not connected." }
    public static let notFound = "There is no such file on the computer."
    public static let isFolder = "That is a folder."
    public static let notReadable = "The file could not be read."
    public static let otherKind = "Only Markdown files and pictures are shown here."
    public static func tooLarge(_ bytes: Int, most: Int) -> String { "The file is \(size(bytes)). Up to \(size(most)) is shown here." }
    public static let tooManyAtOnce = "Too many files were asked for at once. Try again."
    public static let notAPicture = "The picture could not be read."
    public static func pictureTooLarge(_ bytes: Int) -> String { "The picture is \(size(bytes)). Up to \(size(SentPicture.most)) can be sent." }
    public static func notKept(_ reason: String) -> String { "The computer could not keep the picture: \(reason)" }
}

/// A web server on a computer, looked at from a device: its connections go
/// through the one the device has, as `DataFrame.Kind.tunnel` and the
/// `tunnel…` messages.
public enum WebTunnel {
    /// What a side has sent of one connection and the other has not said it
    /// took (`tunnelTook`) is never more, so that neither keeps much of a
    /// large download, nor does it hold up a terminal for long.
    public static let window = 256 * 1024
    /// A side says what it took once it is this much.
    public static let tellAfter = window / 4
    /// The largest piece of a connection in one frame.
    public static let piece = 32 * 1024
    /// How many connections a device has open at once.
    public static let mostOpen = 64
    /// How many other ports are told of with the one asked for.
    public static let mostPorts = 16
}

/// An address of a web server on the computer itself, as its terminal shows
/// it: which port, and the address a device opens.
public struct LocalWebAddress: Equatable, Hashable, Sendable {
    public let url: URL
    public let port: Int

    /// Nil for an address of any other machine.
    public init?(_ text: String) {
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
            let host = parts.host?.lowercased()
        else { return nil }
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // 0.0.0.0 and :: are what a server listens on, not where it is.
        guard ["localhost", "127.0.0.1", "0.0.0.0", "::1", "::"].contains(name) || name.hasSuffix(".localhost") else { return nil }
        if name != "127.0.0.1", !name.hasSuffix(".localhost") { parts.host = "localhost" }
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65_535).contains(port), let url = parts.url else { return nil }
        self.url = url
        self.port = port
    }
}

public enum WebWords {
    public static func nothingListens(_ port: Int, on computer: String) -> String { "Nothing answers on port \(port) of \(computer). Is the server running?" }
    public static let notAllowed = "That port is AgentTerm's own."
    public static let pageStopped = "The page used too much of this device and was stopped, twice."
    public static let noPort = "This device could not open a port for the page. Close other apps and try again."
}
