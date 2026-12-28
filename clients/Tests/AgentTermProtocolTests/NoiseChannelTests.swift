import CryptoKit
import XCTest

@testable import AgentTermProtocol

/// The channel over a network (`NoiseChannel`): as published, and shut to
/// whoever lacks the pairing code's key.
final class NoiseChannelTests: XCTestCase {
    private let sharedKey = Data(repeating: 7, count: NoiseHandshake.keyLength)
    private let prologue = Data("prologue".utf8)

    private func bytes(_ hex: String) -> Data {
        var data = Data()
        var rest = Substring(hex)
        while !rest.isEmpty {
            data.append(UInt8(rest.prefix(2), radix: 16)!)
            rest = rest.dropFirst(2)
        }
        return data
    }

    private func pair() throws -> (phone: NoiseChannel, mac: NoiseChannel) {
        var phone = try NoiseHandshake(initiator: true, sharedKey: sharedKey, prologue: prologue)
        var mac = try NoiseHandshake(initiator: false, sharedKey: sharedKey, prologue: prologue)
        XCTAssertEqual(try mac.readFirst(phone.writeFirst(Data("hello".utf8))), Data("hello".utf8))
        let answer = try mac.writeSecond(Data("welcome".utf8))
        let read = try phone.readSecond(answer.message)
        XCTAssertEqual(read.payload, Data("welcome".utf8))
        return (read.channel, answer.channel)
    }

    /// The vector published for this pattern with cacophony, which snow
    /// tests itself against too.
    func testItIsNoiseAsPublished() throws {
        let key = bytes("54686973206973206d7920417573747269616e20706572737065637469766521")
        let shared = bytes("4a6f686e2047616c74")
        var phone = try NoiseHandshake(
            initiator: true, sharedKey: key, prologue: shared,
            ephemeral: .init(rawRepresentation: bytes("893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a")))
        var mac = try NoiseHandshake(
            initiator: false, sharedKey: key, prologue: shared,
            ephemeral: .init(rawRepresentation: bytes("bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b")))

        let first = try phone.writeFirst(bytes("4c756477696720766f6e204d69736573"))
        XCTAssertEqual(first, bytes("ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c794479b962b8aff8485742ac32f905ba45369e2465fb59e138a93d67a0d1266b6a54"))
        XCTAssertEqual(try mac.readFirst(first), bytes("4c756477696720766f6e204d69736573"))

        var (second, macChannel) = try mac.writeSecond(bytes("4d757272617920526f746862617264"))
        XCTAssertEqual(second, bytes("95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f144808843d6062704d5a9c422a8e834423f8c1feada7e8d0d910a1a2cd030fb584221e3"))
        var phoneChannel = try phone.readSecond(second).channel

        // Then by turns, the phone first.
        let said = [
            ("462e20412e20486179656b", "e632c3763d7669067383433197a3baddf146e9e70ad4b4e9e59e0f"),
            ("4361726c204d656e676572", "64c6bee32ea91c8474bb4c21d7a700109ad45af77b29764ba5eb1e"),
            ("4a65616e2d426170746973746520536179", "e2fa0bed0603b62d3ccac2ecabbf3fe33f3e86514909b323361626266cb2471cc8"),
            ("457567656e2042f6686d20766f6e2042617765726b", "0c01dc9cec1fe4ddd692e8dd32188aa351088dc91183639a53b57aa4692b5ebdef8b8ca111"),
        ]
        for (index, (payload, sealed)) in said.enumerated() {
            if index.isMultiple(of: 2) {
                XCTAssertEqual(try phoneChannel.seal(bytes(payload)), bytes(sealed))
                XCTAssertEqual(try macChannel.open(bytes(sealed)), bytes(payload))
            } else {
                XCTAssertEqual(try macChannel.seal(bytes(payload)), bytes(sealed))
                XCTAssertEqual(try phoneChannel.open(bytes(sealed)), bytes(payload))
            }
        }
    }

    func testAnotherKeyOrAnotherPrologueIsRefused() throws {
        for (key, other) in [(Data(repeating: 8, count: 32), prologue), (sharedKey, Data("another".utf8))] {
            var phone = try NoiseHandshake(initiator: true, sharedKey: key, prologue: other)
            var mac = try NoiseHandshake(initiator: false, sharedKey: sharedKey, prologue: prologue)
            XCTAssertThrowsError(try mac.readFirst(phone.writeFirst()))
        }
        XCTAssertThrowsError(try NoiseHandshake(initiator: true, sharedKey: Data(count: 31), prologue: prologue))
        XCTAssertEqual(NoiseHandshake.newSharedKey().count, NoiseHandshake.keyLength)
        XCTAssertNotEqual(NoiseHandshake.newSharedKey(), NoiseHandshake.newSharedKey())
    }

    /// Whoever is on the way may change, repeat, drop or turn round what it carries.
    func testWhatWasDoneToAMessageOnTheWayIsNoticed() throws {
        var (phone, mac) = try pair()
        let first = try phone.seal(Data("one".utf8))
        let second = try phone.seal(Data("two".utf8))
        var changed = first
        changed[changed.startIndex] ^= 1
        XCTAssertThrowsError(try mac.open(changed))
        XCTAssertThrowsError(try mac.open(second), "one before it is missing")
        XCTAssertThrowsError(try phone.open(first), "sent back to who wrote it")
        XCTAssertThrowsError(try mac.open(Data(count: 3)))
        // None of those used up the place of the true one.
        XCTAssertEqual(try mac.open(first), Data("one".utf8))
        XCTAssertThrowsError(try mac.open(first), "sent twice")
        XCTAssertEqual(try mac.open(second), Data("two".utf8))
    }

    func testTheLongestMessageGoesAndALongerOneIsRefused() throws {
        var (phone, mac) = try pair()
        let longest = Data(repeating: 1, count: NoiseChannel.longestPayload)
        let sealed = try phone.seal(longest)
        XCTAssertEqual(sealed.count, NoiseChannel.longestMessage)
        XCTAssertEqual(try mac.open(sealed), longest)
        XCTAssertThrowsError(try phone.seal(longest + Data([1])))
    }
}
