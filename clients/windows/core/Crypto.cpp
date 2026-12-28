#include "Crypto.h"

#include <windows.h>

#include <bcrypt.h>

#include <stdexcept>

#include "monocypher.h"

namespace agentterm {

static void Check(NTSTATUS status) {
    if (status < 0) throw std::runtime_error("Windows' cryptography failed: " + std::to_string(status));
}

Key32 Sha256(ByteView data) {
    Key32 out;
    Check(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0, const_cast<PUCHAR>(data.data()), ULONG(data.size()), out.data(), ULONG(out.size())));
    return out;
}

Key32 Sha256(ByteView first, ByteView second) {
    Bytes both(first.begin(), first.end());
    Append(both, second);
    return Sha256(both);
}

Key32 HmacSha256(ByteView key, ByteView data) {
    Key32 out;
    Check(BCryptHash(BCRYPT_HMAC_SHA256_ALG_HANDLE, const_cast<PUCHAR>(key.data()), ULONG(key.size()),
        const_cast<PUCHAR>(data.data()), ULONG(data.size()), out.data(), ULONG(out.size())));
    return out;
}

Bytes Sha1(ByteView data) {
    Bytes out(20);
    Check(BCryptHash(BCRYPT_SHA1_ALG_HANDLE, nullptr, 0, const_cast<PUCHAR>(data.data()), ULONG(data.size()), out.data(), ULONG(out.size())));
    return out;
}

Bytes RandomBytes(size_t count) {
    Bytes out(count);
    Check(BCryptGenRandom(nullptr, out.data(), ULONG(count), BCRYPT_USE_SYSTEM_PREFERRED_RNG));
    return out;
}

Key32 X25519PublicKey(const Key32& secret) {
    Key32 out;
    crypto_x25519_public_key(out.data(), secret.data());
    return out;
}

std::optional<Key32> X25519Agree(const Key32& secret, const Key32& remotePublic) {
    Key32 out;
    crypto_x25519(out.data(), secret.data(), remotePublic.data());
    uint8_t any = 0;
    for (const uint8_t byte : out) any |= byte;
    if (any == 0) return std::nullopt;
    return out;
}

Bytes ChaChaSeal(const Key32& key, const std::array<uint8_t, 12>& nonce, ByteView plain, ByteView authenticated) {
    Bytes out(plain.size() + kTagLength);
    crypto_aead_ctx context;
    // Begun anew for each message: from the second on Monocypher goes its own way, not RFC 8439's.
    crypto_aead_init_ietf(&context, key.data(), nonce.data());
    crypto_aead_write(&context, out.data(), out.data() + plain.size(), authenticated.data(), authenticated.size(), plain.data(), plain.size());
    crypto_wipe(&context, sizeof context);
    return out;
}

std::optional<Bytes> ChaChaOpen(const Key32& key, const std::array<uint8_t, 12>& nonce, ByteView sealed, ByteView authenticated) {
    if (sealed.size() < kTagLength) return std::nullopt;
    const size_t length = sealed.size() - kTagLength;
    Bytes out(length);
    crypto_aead_ctx context;
    crypto_aead_init_ietf(&context, key.data(), nonce.data());
    const int failed = crypto_aead_read(&context, out.data(), sealed.data() + length, authenticated.data(), authenticated.size(), sealed.data(), length);
    crypto_wipe(&context, sizeof context);
    if (failed) return std::nullopt;
    return out;
}

namespace {

class AesGcmKey {
public:
    explicit AesGcmKey(const Key32& key) {
        Check(BCryptGenerateSymmetricKey(BCRYPT_AES_GCM_ALG_HANDLE, &handle_, nullptr, 0, const_cast<PUCHAR>(key.data()), ULONG(key.size()), 0));
    }
    ~AesGcmKey() { BCryptDestroyKey(handle_); }
    AesGcmKey(const AesGcmKey&) = delete;
    AesGcmKey& operator=(const AesGcmKey&) = delete;
    BCRYPT_KEY_HANDLE Get() const { return handle_; }

private:
    BCRYPT_KEY_HANDLE handle_ = nullptr;
};

BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO GcmInfo(const uint8_t* nonce, ByteView authenticated, uint8_t* tag) {
    BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
    BCRYPT_INIT_AUTH_MODE_INFO(info);
    info.pbNonce = const_cast<PUCHAR>(nonce);
    info.cbNonce = 12;
    info.pbAuthData = const_cast<PUCHAR>(authenticated.data());
    info.cbAuthData = ULONG(authenticated.size());
    info.pbTag = tag;
    info.cbTag = ULONG(kTagLength);
    return info;
}

}

Bytes AesGcmSeal(const Key32& key, const std::array<uint8_t, 12>& nonce, ByteView plain, ByteView authenticated) {
    const AesGcmKey aes(key);
    Bytes out(nonce.begin(), nonce.end());
    out.resize(nonce.size() + plain.size() + kTagLength);
    auto info = GcmInfo(nonce.data(), authenticated, out.data() + nonce.size() + plain.size());
    ULONG written = 0;
    Check(BCryptEncrypt(aes.Get(), const_cast<PUCHAR>(plain.data()), ULONG(plain.size()), &info, nullptr, 0, out.data() + nonce.size(), ULONG(plain.size()), &written, 0));
    return out;
}

std::optional<Bytes> AesGcmOpen(const Key32& key, ByteView combined, ByteView authenticated) {
    if (combined.size() < 12 + kTagLength) return std::nullopt;
    const AesGcmKey aes(key);
    const size_t length = combined.size() - 12 - kTagLength;
    Bytes tag(combined.end() - kTagLength, combined.end()), out(length);
    auto info = GcmInfo(combined.data(), authenticated, tag.data());
    ULONG written = 0;
    const NTSTATUS status = BCryptDecrypt(aes.Get(), const_cast<PUCHAR>(combined.data() + 12), ULONG(length), &info, nullptr, 0, out.data(), ULONG(length), &written, 0);
    if (status < 0) return std::nullopt;
    return out;
}

bool ConstantTimeEquals(std::string_view a, std::string_view b) {
    if (a.size() != b.size()) return false;
    uint8_t different = 0;
    for (size_t i = 0; i < a.size(); ++i) different |= uint8_t(a[i] ^ b[i]);
    return different == 0;
}

}
