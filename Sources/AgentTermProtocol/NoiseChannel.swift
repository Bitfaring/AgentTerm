import CryptoKit
import Foundation

/// The handshake two devices make over a network, which reads nothing of
/// what they say: Noise `NNpsk0` over X25519, ChaCha20-Poly1305 and SHA-256
/// (noiseprotocol.org, revision 34). The shared key comes from the pairing
/// code, so who does not have it fails at the first message.
///
/// The iPhone starts: `writeFirst`, then `readSecond`. The Mac answers:
/// `readFirst`, then `writeSecond`. Both then have a `NoiseChannel`.
public struct NoiseHandshake {
    public enum Failure: Error, Equatable {
        /// The shared key is not 32 bytes.
        case badKey
        /// A message too short to be one of the handshake's.
        case truncated
        /// A step taken out of its order.
        case outOfOrder
    }

    static let protocolName = "Noise_NNpsk0_25519_ChaChaPoly_SHA256"
    public static let keyLength = 32

    private enum Step { case first, second, done }

    private let isInitiator: Bool
    private let ephemeral: Curve25519.KeyAgreement.PrivateKey
    private let sharedKey: Data
    private var step = Step.first
    private var chainingKey: Data
    private var hash: Data
    private var cipher: NoiseCipher?
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?

    /// `prologue` is what both sides already agree on, such as the key's name and
    /// the version: a handshake with another one fails.
    public init(initiator: Bool, sharedKey: Data, prologue: Data) throws {
        try self.init(initiator: initiator, sharedKey: sharedKey, prologue: prologue, ephemeral: .init())
    }

    /// With a given ephemeral key, for the published vectors only.
    init(initiator: Bool, sharedKey: Data, prologue: Data, ephemeral: Curve25519.KeyAgreement.PrivateKey) throws {
        guard sharedKey.count == Self.keyLength else { throw Failure.badKey }
        isInitiator = initiator
        self.sharedKey = sharedKey
        self.ephemeral = ephemeral
        // The name is longer than a hash, so its hash stands for it.
        hash = Data(SHA256.hash(data: Data(Self.protocolName.utf8)))
        chainingKey = hash
        mixHash(prologue)
    }

    /// A new shared key, for a pairing code.
    public static func newSharedKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    // MARK: The iPhone's side

    public mutating func writeFirst(_ payload: Data = Data()) throws -> Data {
        guard isInitiator, step == .first else { throw Failure.outOfOrder }
        mixKeyAndHash(sharedKey)
        let key = ephemeral.publicKey.rawRepresentation
        mixPublicKey(key)
        let sealed = try encryptAndHash(payload)
        step = .second
        return key + sealed
    }

    public mutating func readSecond(_ message: Data) throws -> (payload: Data, channel: NoiseChannel) {
        guard isInitiator, step == .second else { throw Failure.outOfOrder }
        let (key, sealed) = try Self.split(message)
        let remote = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
        mixPublicKey(key)
        try mixAgreement(with: remote)
        let payload = try decryptAndHash(sealed)
        return (payload, finish())
    }

    // MARK: The Mac's side

    public mutating func readFirst(_ message: Data) throws -> Data {
        guard !isInitiator, step == .first else { throw Failure.outOfOrder }
        let (key, sealed) = try Self.split(message)
        mixKeyAndHash(sharedKey)
        remoteEphemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
        mixPublicKey(key)
        let payload = try decryptAndHash(sealed)
        step = .second
        return payload
    }

    public mutating func writeSecond(_ payload: Data = Data()) throws -> (message: Data, channel: NoiseChannel) {
        guard !isInitiator, step == .second, let remoteEphemeral else { throw Failure.outOfOrder }
        let key = ephemeral.publicKey.rawRepresentation
        mixPublicKey(key)
        try mixAgreement(with: remoteEphemeral)
        let sealed = try encryptAndHash(payload)
        return (key + sealed, finish())
    }

    // MARK: Noise's symmetric state

    private static func split(_ message: Data) throws -> (key: Data, sealed: Data) {
        guard message.count >= keyLength + NoiseCipher.tagLength else { throw Failure.truncated }
        return (Data(message.prefix(keyLength)), Data(message.dropFirst(keyLength)))
    }

    private mutating func mixHash(_ data: Data) {
        hash = Data(SHA256.hash(data: hash + data))
    }

    /// A public key is hashed and, in a pattern with a shared key, mixed
    /// into the keys too.
    private mutating func mixPublicKey(_ key: Data) {
        mixHash(key)
        mixKey(key)
    }

    private mutating func mixKey(_ material: Data) {
        let keys = Self.derive(chainingKey, material, count: 2)
        chainingKey = keys[0]
        cipher = NoiseCipher(key: keys[1])
    }

    private mutating func mixKeyAndHash(_ material: Data) {
        let keys = Self.derive(chainingKey, material, count: 3)
        chainingKey = keys[0]
        mixHash(keys[1])
        cipher = NoiseCipher(key: keys[2])
    }

    private mutating func mixAgreement(with key: Curve25519.KeyAgreement.PublicKey) throws {
        let agreed = try ephemeral.sharedSecretFromKeyAgreement(with: key)
        mixKey(agreed.withUnsafeBytes { Data($0) })
    }

    private mutating func encryptAndHash(_ payload: Data) throws -> Data {
        guard cipher != nil else { throw Failure.outOfOrder }
        let sealed = try cipher!.seal(payload, authenticating: hash)
        mixHash(sealed)
        return sealed
    }

    private mutating func decryptAndHash(_ sealed: Data) throws -> Data {
        guard cipher != nil else { throw Failure.outOfOrder }
        let payload = try cipher!.open(sealed, authenticating: hash)
        mixHash(sealed)
        return payload
    }

    private mutating func finish() -> NoiseChannel {
        step = .done
        let keys = Self.derive(chainingKey, Data(), count: 2)
        let fromInitiator = NoiseCipher(key: keys[0])
        let fromResponder = NoiseCipher(key: keys[1])
        return isInitiator
            ? NoiseChannel(sending: fromInitiator, receiving: fromResponder)
            : NoiseChannel(sending: fromResponder, receiving: fromInitiator)
    }

    /// Noise's HKDF: HMAC-SHA256, each output made from the one before.
    private static func derive(_ chainingKey: Data, _ material: Data, count: Int) -> [Data] {
        func hmac(_ key: Data, _ data: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
        }
        let extracted = hmac(chainingKey, material)
        var outputs: [Data] = []
        for index in 1...count {
            outputs.append(hmac(extracted, (outputs.last ?? Data()) + Data([UInt8(index)])))
        }
        return outputs
    }
}

/// What two devices say to each other after the handshake. Messages are
/// opened in the order they were sealed: one lost, repeated, changed or out
/// of its place does not open, and the connection is then to be closed.
public struct NoiseChannel {
    /// Noise's own limit for a message, its tag included.
    public static let longestMessage = 65535
    public static let longestPayload = longestMessage - NoiseCipher.tagLength

    private var sending: NoiseCipher
    private var receiving: NoiseCipher

    init(sending: NoiseCipher, receiving: NoiseCipher) {
        self.sending = sending
        self.receiving = receiving
    }

    public mutating func seal(_ payload: Data) throws -> Data {
        try sending.seal(payload, authenticating: Data())
    }

    public mutating func open(_ message: Data) throws -> Data {
        try receiving.open(message, authenticating: Data())
    }
}

/// ChaCha20-Poly1305 with Noise's counted nonce: a key never seals two
/// messages with the same one.
struct NoiseCipher {
    enum Failure: Error, Equatable {
        case tooLong
        case truncated
        /// Every nonce was used: the connection has to be made again.
        case exhausted
    }

    static let tagLength = 16

    private let key: SymmetricKey
    private var count: UInt64 = 0

    init(key: Data) {
        self.key = SymmetricKey(data: key)
    }

    mutating func seal(_ payload: Data, authenticating data: Data) throws -> Data {
        guard payload.count <= NoiseChannel.longestPayload else { throw Failure.tooLong }
        let box = try ChaChaPoly.seal(payload, using: key, nonce: nonce(), authenticating: data)
        count += 1
        return box.ciphertext + box.tag
    }

    mutating func open(_ message: Data, authenticating data: Data) throws -> Data {
        guard message.count <= NoiseChannel.longestMessage else { throw Failure.tooLong }
        guard message.count >= Self.tagLength else { throw Failure.truncated }
        let box = try ChaChaPoly.SealedBox(nonce: nonce(), ciphertext: message.dropLast(Self.tagLength), tag: message.suffix(Self.tagLength))
        let payload = try ChaChaPoly.open(box, using: key, authenticating: data)
        // Only once it opened: a forged message must not use up a nonce.
        count += 1
        return payload
    }

    /// Four bytes of zero, then the count, its lowest byte first. The
    /// highest count is kept by Noise for itself.
    private func nonce() throws -> ChaChaPoly.Nonce {
        guard count < .max else { throw Failure.exhausted }
        return try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.littleEndian) { Data($0) })
    }
}
