import CryptoKit
import Foundation

/// The key two devices make their channel with. It is made from a secret
/// both already have, so nothing more is put in the pairing code or kept:
/// the pairing code itself while pairing, and afterwards the device's token,
/// of which the Mac keeps only the hash.
///
/// The token is still asked for inside the channel: this key says who the
/// two are talking to, not what they may do.
public struct ChannelKey: Equatable, Sendable {
    /// Noise's shared key.
    public let sharedKey: Data
    /// Which key it is, said in the open so that the Mac can find it. It
    /// tells nothing of the key.
    public let id: Data

    public static let idLength = 16

    private init(secret: Data) {
        sharedKey = Self.hash("agentterm channel key", secret)
        id = Self.hash("agentterm channel id", sharedKey).prefix(Self.idLength)
    }

    public init(pairingCode: String) {
        self.init(secret: Data(SHA256.hash(data: Data(pairingCode.utf8))))
    }

    public init(token: String) {
        self.init(secret: Data(SHA256.hash(data: Data(token.utf8))))
    }

    /// From the hash of a token, in hexadecimal, as the Mac keeps it.
    public init?(tokenHash: String) {
        guard tokenHash.utf8.count == 64 else { return nil }
        var secret = Data()
        var rest = Substring(tokenHash)
        while !rest.isEmpty {
            guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            secret.append(byte)
            rest = rest.dropFirst(2)
        }
        self.init(secret: secret)
    }

    private static func hash(_ label: String, _ data: Data) -> Data {
        Data(SHA256.hash(data: Data(label.utf8) + data))
    }
}

/// The first two messages of a connection that is to be secret: the device's
/// greeting, which names its key, and the Mac's answer.
public enum SecureGreeting {
    public enum Failure: Error, Equatable {
        /// Not a greeting of this kind.
        case notAGreeting
        /// The Mac has no such key: the code ran out, or the device was removed.
        case unknownKey
    }

    private static let mark = Data("ATS1".utf8)
    /// The Mac's whole answer when it does not know the key.
    public static let unknownKey = Data([0])

    private static func prologue(_ id: Data) -> Data { mark + id }

    /// The device's side: what to send, and how to read the answer.
    public static func start(_ key: ChannelKey) throws -> (message: Data, handshake: NoiseHandshake) {
        var handshake = try NoiseHandshake(initiator: true, sharedKey: key.sharedKey, prologue: prologue(key.id))
        return (mark + key.id + (try handshake.writeFirst()), handshake)
    }

    public static func finish(_ handshake: NoiseHandshake, answer: Data) throws -> NoiseChannel {
        guard answer != unknownKey else { throw Failure.unknownKey }
        var handshake = handshake
        return try handshake.readSecond(answer).channel
    }

    /// Which key a greeting names; nil when it is no greeting.
    public static func keyID(of message: Data) -> Data? {
        guard message.count > mark.count + ChannelKey.idLength, message.prefix(mark.count) == mark else { return nil }
        return Data(message.dropFirst(mark.count).prefix(ChannelKey.idLength))
    }

    /// The Mac's side: its answer, and the channel.
    public static func answer(_ message: Data, key: ChannelKey) throws -> (message: Data, channel: NoiseChannel) {
        guard let id = keyID(of: message), id == key.id else { throw Failure.notAGreeting }
        var handshake = try NoiseHandshake(initiator: false, sharedKey: key.sharedKey, prologue: prologue(id))
        _ = try handshake.readFirst(Data(message.dropFirst(mark.count + ChannelKey.idLength)))
        return try handshake.writeSecond()
    }
}

/// Seals what one side sends. A message may be longer than Noise allows for
/// one of its own: it goes in pieces, each beginning with a byte that says
/// whether it is text and whether more follows.
public struct SecureSender {
    fileprivate static let isText: UInt8 = 1
    fileprivate static let hasMore: UInt8 = 2

    private var channel: NoiseChannel

    public init(_ channel: NoiseChannel) {
        self.channel = channel
    }

    public mutating func seal(_ data: Data, isText: Bool) throws -> [Data] {
        let most = NoiseChannel.longestPayload - 1
        var pieces: [Data] = []
        var rest = data[...]
        repeat {
            let piece = rest.prefix(most)
            rest = rest.dropFirst(piece.count)
            let kind = (isText ? Self.isText : 0) | (rest.isEmpty ? 0 : Self.hasMore)
            pieces.append(try channel.seal(Data([kind]) + piece))
        } while !rest.isEmpty
        return pieces
    }
}

/// Opens what the other side sent, and joins its pieces.
public struct SecureReceiver {
    public enum Failure: Error, Equatable {
        case empty
        case tooLong
    }

    /// As long as a message may be without a channel (`maximumMessageSize`).
    public static let longestMessage = 4 * 1024 * 1024

    private var channel: NoiseChannel
    private var joined = Data()

    public init(_ channel: NoiseChannel) {
        self.channel = channel
    }

    /// The whole message, once its last piece is here; nil until then. What
    /// throws ends the connection: nothing after it can be trusted.
    public mutating func open(_ piece: Data) throws -> (data: Data, isText: Bool)? {
        let opened = try channel.open(piece)
        guard let kind = opened.first else { throw Failure.empty }
        guard joined.count + opened.count - 1 <= Self.longestMessage else { throw Failure.tooLong }
        joined.append(opened.dropFirst())
        guard kind & SecureSender.hasMore == 0 else { return nil }
        defer { joined = Data() }
        return (joined, kind & SecureSender.isText != 0)
    }
}
