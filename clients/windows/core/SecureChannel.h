#pragma once
#include <array>
#include <optional>
#include <string_view>
#include <utility>
#include <vector>

#include "Bytes.h"
#include "Crypto.h"

// The channel of clients/Sources/AgentTermProtocol/Wire/NoiseChannel.swift and SecureChannel.swift, byte for byte:
// Noise NNpsk0 over X25519, ChaCha20-Poly1305 and SHA-256, with a key made of what both sides
// already have.

namespace agentterm {

/// ChaCha20-Poly1305 with Noise's counted nonce: a key never seals two messages with the same one.
class NoiseCipher {
public:
    explicit NoiseCipher(const Key32& key) : key_(key) {}
    std::optional<Bytes> Seal(ByteView payload, ByteView authenticated);
    std::optional<Bytes> Open(ByteView message, ByteView authenticated);

private:
    std::array<uint8_t, 12> Nonce() const;

    Key32 key_;
    uint64_t count_ = 0;
};

struct NoiseChannel {
    /// Noise's own limit for a message, its tag included.
    static constexpr size_t kLongestMessage = 65535;
    static constexpr size_t kLongestPayload = kLongestMessage - kTagLength;

    NoiseCipher sending;
    NoiseCipher receiving;
};

class NoiseHandshake {
public:
    NoiseHandshake(bool isInitiator, const Key32& sharedKey, ByteView prologue);
    /// With a given ephemeral key, for the published vectors only.
    NoiseHandshake(bool isInitiator, const Key32& sharedKey, ByteView prologue, const Key32& ephemeral);

    // The device's side.
    std::optional<Bytes> WriteFirst(ByteView payload = {});
    std::optional<std::pair<Bytes, NoiseChannel>> ReadSecond(ByteView message);
    // The host's side.
    std::optional<Bytes> ReadFirst(ByteView message);
    std::optional<std::pair<Bytes, NoiseChannel>> WriteSecond(ByteView payload = {});

private:
    enum class Step { First, Second, Done };

    void MixHash(ByteView data);
    void MixKey(ByteView material);
    void MixKeyAndHash(ByteView material);
    void MixPublicKey(const Key32& key);
    bool MixAgreement(const Key32& remote);
    std::optional<Bytes> EncryptAndHash(ByteView payload);
    std::optional<Bytes> DecryptAndHash(ByteView sealed);
    NoiseChannel Finish();

    bool isInitiator_;
    Key32 sharedKey_;
    Key32 ephemeral_;
    Key32 ephemeralPublic_;
    Step step_ = Step::First;
    Key32 chainingKey_;
    Key32 hash_;
    std::optional<NoiseCipher> cipher_;
    Key32 remote_{};
};

/// The key two devices make their channel with, made of the pairing code or of the device's token.
struct ChannelKey {
    static constexpr size_t kIdLength = 16;
    Key32 sharedKey;
    /// Said in the open so that the host can find the key. It tells nothing of it.
    std::array<uint8_t, kIdLength> id;

    /// Of a pairing code, or of a token.
    static ChannelKey OfText(std::string_view codeOrToken);
    /// Of the hash of a token, in hexadecimal, as the host keeps it.
    static std::optional<ChannelKey> OfTokenHash(std::string_view hex);
    static ChannelKey OfSecret(ByteView secret);
};

/// The first two messages of a connection that is to be secret.
namespace greeting {

/// The host's whole answer when it does not know the key.
inline constexpr uint8_t kUnknownKey = 0;

std::pair<Bytes, NoiseHandshake> Start(const ChannelKey& key);
/// Which key a greeting names; nothing when it is no greeting.
std::optional<std::array<uint8_t, ChannelKey::kIdLength>> KeyId(ByteView message);
std::optional<std::pair<Bytes, NoiseChannel>> Answer(ByteView message, const ChannelKey& key);

}

/// Seals what one side sends. A long message goes in pieces.
class SecureSender {
public:
    explicit SecureSender(NoiseCipher cipher) : cipher_(std::move(cipher)) {}
    /// Empty when nothing more can be sealed.
    std::vector<Bytes> Seal(ByteView data, bool isText);

private:
    NoiseCipher cipher_;
};

/// Opens what the other side sent, and joins its pieces.
class SecureReceiver {
public:
    static constexpr size_t kLongestMessage = 4 * 1024 * 1024;
    struct Message {
        Bytes data;
        bool isText;
    };

    explicit SecureReceiver(NoiseCipher cipher) : cipher_(std::move(cipher)) {}
    /// False when it does not open: the connection is then to be closed. `message` is filled once
    /// its last piece is here.
    bool Open(ByteView piece, std::optional<Message>& message);

private:
    NoiseCipher cipher_;
    Bytes joined_;
};

}
