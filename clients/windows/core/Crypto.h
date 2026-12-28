#pragma once
#include <array>
#include <optional>

#include "Bytes.h"

namespace agentterm {

using Key32 = std::array<uint8_t, 32>;

/// Of Windows' own (BCrypt).
Key32 Sha256(ByteView data);
Key32 Sha256(ByteView first, ByteView second);
Key32 HmacSha256(ByteView key, ByteView data);
Bytes Sha1(ByteView data);
Bytes RandomBytes(size_t count);

/// X25519 and ChaCha20-Poly1305 (RFC 8439) are Monocypher's: Windows 10 has no ChaCha20-Poly1305.
Key32 X25519PublicKey(const Key32& secret);
/// Nothing when what comes out is no secret, as for a public key made up for that.
std::optional<Key32> X25519Agree(const Key32& secret, const Key32& remotePublic);

constexpr size_t kTagLength = 16;
Bytes ChaChaSeal(const Key32& key, const std::array<uint8_t, 12>& nonce, ByteView plain, ByteView authenticated);
std::optional<Bytes> ChaChaOpen(const Key32& key, const std::array<uint8_t, 12>& nonce, ByteView sealed, ByteView authenticated);

/// AES-256-GCM as CryptoKit writes it whole: the nonce, what is sealed, the tag.
Bytes AesGcmSeal(const Key32& key, const std::array<uint8_t, 12>& nonce, ByteView plain, ByteView authenticated);
std::optional<Bytes> AesGcmOpen(const Key32& key, ByteView combined, ByteView authenticated);

/// In a time that tells nothing of where the two differ.
bool ConstantTimeEquals(std::string_view a, std::string_view b);

}
