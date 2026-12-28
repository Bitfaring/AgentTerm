#include "SecureChannel.h"

#include <algorithm>
#include <limits>

#include "Text.h"

namespace agentterm {

namespace {

constexpr std::string_view kProtocolName = "Noise_NNpsk0_25519_ChaChaPoly_SHA256";
constexpr std::string_view kMark = "ATS1";
constexpr uint8_t kIsText = 1;
constexpr uint8_t kHasMore = 2;

Key32 ToKey(ByteView bytes) {
    Key32 out{};
    std::copy_n(bytes.begin(), std::min(bytes.size(), out.size()), out.begin());
    return out;
}

/// Noise's HKDF: each output made from the one before.
std::array<Key32, 3> Derive(const Key32& chainingKey, ByteView material) {
    const Key32 extracted = HmacSha256(chainingKey, material);
    std::array<Key32, 3> outputs{};
    Bytes input;
    for (uint8_t index = 0; index < 3; ++index) {
        input.push_back(uint8_t(index + 1));
        outputs[index] = HmacSha256(extracted, input);
        input.assign(outputs[index].begin(), outputs[index].end());
    }
    return outputs;
}

Bytes Prologue(ByteView id) {
    Bytes out = ToBytes(kMark);
    Append(out, id);
    return out;
}

}

std::array<uint8_t, 12> NoiseCipher::Nonce() const {
    std::array<uint8_t, 12> nonce{};
    for (size_t i = 0; i < 8; ++i) nonce[4 + i] = uint8_t(count_ >> (8 * i));
    return nonce;
}

std::optional<Bytes> NoiseCipher::Seal(ByteView payload, ByteView authenticated) {
    if (payload.size() > NoiseChannel::kLongestPayload || count_ == std::numeric_limits<uint64_t>::max()) return std::nullopt;
    Bytes sealed = ChaChaSeal(key_, Nonce(), payload, authenticated);
    ++count_;
    return sealed;
}

std::optional<Bytes> NoiseCipher::Open(ByteView message, ByteView authenticated) {
    if (message.size() > NoiseChannel::kLongestMessage || count_ == std::numeric_limits<uint64_t>::max()) return std::nullopt;
    auto opened = ChaChaOpen(key_, Nonce(), message, authenticated);
    // Only once it opened: a forged message must not use up a nonce.
    if (opened) ++count_;
    return opened;
}

NoiseHandshake::NoiseHandshake(bool isInitiator, const Key32& sharedKey, ByteView prologue)
    : NoiseHandshake(isInitiator, sharedKey, prologue, ToKey(RandomBytes(32))) {}

NoiseHandshake::NoiseHandshake(bool isInitiator, const Key32& sharedKey, ByteView prologue, const Key32& ephemeral)
    : isInitiator_(isInitiator), sharedKey_(sharedKey), ephemeral_(ephemeral), ephemeralPublic_(X25519PublicKey(ephemeral)),
      // The name is longer than a hash, so its hash stands for it.
      chainingKey_(Sha256(AsBytes(kProtocolName))), hash_(chainingKey_) {
    MixHash(prologue);
}

void NoiseHandshake::MixHash(ByteView data) {
    hash_ = Sha256(hash_, data);
}

void NoiseHandshake::MixKey(ByteView material) {
    const auto keys = Derive(chainingKey_, material);
    chainingKey_ = keys[0];
    cipher_.emplace(keys[1]);
}

void NoiseHandshake::MixKeyAndHash(ByteView material) {
    const auto keys = Derive(chainingKey_, material);
    chainingKey_ = keys[0];
    MixHash(keys[1]);
    cipher_.emplace(keys[2]);
}

void NoiseHandshake::MixPublicKey(const Key32& key) {
    // In a pattern with a shared key it is mixed into the keys too.
    MixHash(key);
    MixKey(key);
}

bool NoiseHandshake::MixAgreement(const Key32& remote) {
    const auto agreed = X25519Agree(ephemeral_, remote);
    if (!agreed) return false;
    MixKey(*agreed);
    return true;
}

std::optional<Bytes> NoiseHandshake::EncryptAndHash(ByteView payload) {
    auto sealed = cipher_->Seal(payload, hash_);
    if (sealed) MixHash(*sealed);
    return sealed;
}

std::optional<Bytes> NoiseHandshake::DecryptAndHash(ByteView sealed) {
    auto payload = cipher_->Open(sealed, hash_);
    if (payload) MixHash(sealed);
    return payload;
}

NoiseChannel NoiseHandshake::Finish() {
    step_ = Step::Done;
    const auto keys = Derive(chainingKey_, {});
    const NoiseCipher fromInitiator(keys[0]), fromResponder(keys[1]);
    return isInitiator_ ? NoiseChannel{fromInitiator, fromResponder} : NoiseChannel{fromResponder, fromInitiator};
}

static Bytes Joined(const Key32& key, const Bytes& sealed) {
    Bytes out(key.begin(), key.end());
    Append(out, sealed);
    return out;
}

std::optional<Bytes> NoiseHandshake::WriteFirst(ByteView payload) {
    if (!isInitiator_ || step_ != Step::First) return std::nullopt;
    MixKeyAndHash(sharedKey_);
    MixPublicKey(ephemeralPublic_);
    const auto sealed = EncryptAndHash(payload);
    if (!sealed) return std::nullopt;
    step_ = Step::Second;
    return Joined(ephemeralPublic_, *sealed);
}

std::optional<std::pair<Bytes, NoiseChannel>> NoiseHandshake::ReadSecond(ByteView message) {
    if (!isInitiator_ || step_ != Step::Second || message.size() < 32 + kTagLength) return std::nullopt;
    const Key32 remote = ToKey(message.first(32));
    MixPublicKey(remote);
    if (!MixAgreement(remote)) return std::nullopt;
    auto payload = DecryptAndHash(message.subspan(32));
    if (!payload) return std::nullopt;
    return std::pair(std::move(*payload), Finish());
}

std::optional<Bytes> NoiseHandshake::ReadFirst(ByteView message) {
    if (isInitiator_ || step_ != Step::First || message.size() < 32 + kTagLength) return std::nullopt;
    remote_ = ToKey(message.first(32));
    MixKeyAndHash(sharedKey_);
    MixPublicKey(remote_);
    auto payload = DecryptAndHash(message.subspan(32));
    if (payload) step_ = Step::Second;
    return payload;
}

std::optional<std::pair<Bytes, NoiseChannel>> NoiseHandshake::WriteSecond(ByteView payload) {
    if (isInitiator_ || step_ != Step::Second) return std::nullopt;
    MixPublicKey(ephemeralPublic_);
    if (!MixAgreement(remote_)) return std::nullopt;
    const auto sealed = EncryptAndHash(payload);
    if (!sealed) return std::nullopt;
    return std::pair(Joined(ephemeralPublic_, *sealed), Finish());
}

ChannelKey ChannelKey::OfSecret(ByteView secret) {
    ChannelKey key;
    key.sharedKey = Sha256(AsBytes("agentterm channel key"), secret);
    const Key32 id = Sha256(AsBytes("agentterm channel id"), key.sharedKey);
    std::copy_n(id.begin(), kIdLength, key.id.begin());
    return key;
}

ChannelKey ChannelKey::OfText(std::string_view codeOrToken) {
    return OfSecret(Sha256(AsBytes(codeOrToken)));
}

std::optional<ChannelKey> ChannelKey::OfTokenHash(std::string_view hex) {
    const auto secret = FromHex(hex);
    if (!secret || secret->size() != 32) return std::nullopt;
    return OfSecret(*secret);
}

namespace greeting {

std::pair<Bytes, NoiseHandshake> Start(const ChannelKey& key) {
    NoiseHandshake handshake(true, key.sharedKey, Prologue(key.id));
    Bytes message = Prologue(key.id);
    Append(message, *handshake.WriteFirst());
    return {std::move(message), std::move(handshake)};
}

std::optional<std::array<uint8_t, ChannelKey::kIdLength>> KeyId(ByteView message) {
    const size_t start = kMark.size() + ChannelKey::kIdLength;
    if (message.size() <= start || AsText(message.first(kMark.size())) != kMark) return std::nullopt;
    std::array<uint8_t, ChannelKey::kIdLength> id;
    std::copy_n(message.begin() + kMark.size(), id.size(), id.begin());
    return id;
}

std::optional<std::pair<Bytes, NoiseChannel>> Answer(ByteView message, const ChannelKey& key) {
    const auto id = KeyId(message);
    if (!id || *id != key.id) return std::nullopt;
    NoiseHandshake handshake(false, key.sharedKey, Prologue(*id));
    if (!handshake.ReadFirst(message.subspan(kMark.size() + ChannelKey::kIdLength))) return std::nullopt;
    return handshake.WriteSecond();
}

}

std::vector<Bytes> SecureSender::Seal(ByteView data, bool isText) {
    constexpr size_t kMost = NoiseChannel::kLongestPayload - 1;
    std::vector<Bytes> pieces;
    do {
        const ByteView piece = data.first(std::min(kMost, data.size()));
        data = data.subspan(piece.size());
        Bytes plain;
        plain.reserve(piece.size() + 1);
        plain.push_back(uint8_t((isText ? kIsText : 0) | (data.empty() ? 0 : kHasMore)));
        Append(plain, piece);
        auto sealed = cipher_.Seal(plain, {});
        if (!sealed) return {};
        pieces.push_back(std::move(*sealed));
    } while (!data.empty());
    return pieces;
}

bool SecureReceiver::Open(ByteView piece, std::optional<Message>& message) {
    const auto opened = cipher_.Open(piece, {});
    if (!opened || opened->empty() || joined_.size() + opened->size() - 1 > kLongestMessage) return false;
    Append(joined_, ByteView(*opened).subspan(1));
    if ((opened->front() & kHasMore) == 0) {
        message = Message{std::move(joined_), (opened->front() & kIsText) != 0};
        joined_ = {};
    }
    return true;
}

}
