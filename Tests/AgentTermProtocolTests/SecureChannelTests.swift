import CryptoKit
import XCTest

@testable import AgentTermProtocol

/// What stands on `NoiseChannel`: the keys both sides already have, the
/// greeting, and messages longer than one of Noise's.
final class SecureChannelTests: XCTestCase {
    private func channels(_ key: ChannelKey) throws -> (phone: NoiseChannel, mac: NoiseChannel) {
        let (greeting, handshake) = try SecureGreeting.start(key)
        XCTAssertEqual(SecureGreeting.keyID(of: greeting), key.id)
        let answer = try SecureGreeting.answer(greeting, key: key)
        return (try SecureGreeting.finish(handshake, answer: answer.message), answer.channel)
    }

    /// The Mac keeps only a token's hash, and has the device's key by it.
    func testBothSidesHaveTheSameKeyWithoutKeepingMore() throws {
        let hash = SHA256.hash(data: Data("token".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(ChannelKey(tokenHash: hash), ChannelKey(token: "token"))
        XCTAssertNotEqual(ChannelKey(token: "token"), ChannelKey(token: "another"))
        XCTAssertEqual(ChannelKey(token: "token").id.count, ChannelKey.idLength)
        XCTAssertNil(ChannelKey(tokenHash: "abc"))
        XCTAssertNil(ChannelKey(tokenHash: String(repeating: "z", count: 64)))
        // What is said in the open is neither the key nor the hash kept.
        XCTAssertFalse(ChannelKey(token: "token").sharedKey.starts(with: ChannelKey(token: "token").id))
    }

    func testAGreetingWithAnotherKeyOpensNothing() throws {
        let (greeting, handshake) = try SecureGreeting.start(ChannelKey(pairingCode: "code"))
        XCTAssertThrowsError(try SecureGreeting.answer(greeting, key: ChannelKey(pairingCode: "another")))
        // Its name put in place of the other's: the key still does not fit.
        var forged = greeting
        forged.replaceSubrange(4..<(4 + ChannelKey.idLength), with: ChannelKey(pairingCode: "another").id)
        XCTAssertThrowsError(try SecureGreeting.answer(forged, key: ChannelKey(pairingCode: "another")))
        XCTAssertThrowsError(try SecureGreeting.finish(handshake, answer: SecureGreeting.unknownKey)) {
            XCTAssertEqual($0 as? SecureGreeting.Failure, .unknownKey)
        }
        XCTAssertNil(SecureGreeting.keyID(of: Data("{\"hello\":{}}".utf8)))
        XCTAssertNil(SecureGreeting.keyID(of: Data()))
    }

    func testMessagesOfEveryLengthArriveWhole() throws {
        let (phone, mac) = try channels(ChannelKey(token: "token"))
        var sender = SecureSender(phone)
        var receiver = SecureReceiver(mac)
        for (count, pieces) in [(0, 1), (1, 1), (NoiseChannel.longestPayload - 1, 1), (NoiseChannel.longestPayload, 2), (300_000, 5)] {
            let message = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
            for isText in [true, false] {
                let sealed = try sender.seal(message, isText: isText)
                XCTAssertEqual(sealed.count, pieces)
                for piece in sealed.dropLast() { XCTAssertNil(try receiver.open(piece)) }
                let whole = try XCTUnwrap(receiver.open(sealed.last!))
                XCTAssertEqual(whole.data, message)
                XCTAssertEqual(whole.isText, isText)
            }
        }
    }

    /// A peer that never ends a message does not fill the Mac's memory.
    func testAMessageThatIsTooLongIsRefused() throws {
        let (phone, mac) = try channels(ChannelKey(token: "token"))
        var sender = SecureSender(phone)
        var receiver = SecureReceiver(mac)
        let pieces = try sender.seal(Data(count: SecureReceiver.longestMessage + 1), isText: false)
        for piece in pieces.dropLast() { XCTAssertNil(try receiver.open(piece)) }
        XCTAssertThrowsError(try receiver.open(pieces.last!)) { XCTAssertEqual($0 as? SecureReceiver.Failure, .tooLong) }
    }
}
