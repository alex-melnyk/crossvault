// Values sealed with the store's Windows Hello key (requireAuthentication).
// The prompt itself is in hello_windows.cpp; this part has no WinRT
// dependency, so the tests run it with a fake HelloProvider.

#include <string>

#include "vault.h"
#include "vault_internal.h"

namespace crossvault_windows {

namespace {

constexpr size_t kNonceBytes = 12;
constexpr size_t kTagBytes = 16;

}  // namespace

std::wstring HelloKeyName(const StoreOptions& options) {
  return TpmKeyName(options);
}

std::string HelloChallenge(const StoreOptions& options) {
  return "crossvault-hello-v1:" + options.name_space;
}

HelloSecret DeriveHelloSecret(const std::string& public_key,
                              const std::string& signature) {
  HelloSecret secret;
  secret.key_id = internal::Sha256(public_key).substr(0, internal::kHelloKeyIdBytes);
  std::string material = "crossvault-hello-v1" + signature;
  internal::ScopedWipe wipe_material(material);
  secret.aes_key = internal::Sha256(material);
  return secret;
}

namespace internal {

std::string HelloWrap(const HelloSecret& secret, const std::string& key,
                      const std::string& inner) {
  std::string nonce(kNonceBytes, '\0');
  RandomBytes(nonce.data(), nonce.size());
  std::string tag;
  const std::string cipher = AesGcmEncrypt(secret.aes_key, nonce, key, inner, &tag);
  std::string payload;
  payload.reserve(kHelloKeyIdBytes + kNonceBytes + kTagBytes + cipher.size());
  payload += secret.key_id;
  payload += nonce;
  payload += tag;
  payload += cipher;
  return payload;
}

std::string HelloKeyIdOf(const std::string& payload) {
  if (payload.size() < kHelloKeyIdBytes + kNonceBytes + kTagBytes) {
    throw MakeError(error_code::kDataCorrupted,
                    "Windows Hello payload is truncated.");
  }
  return payload.substr(0, kHelloKeyIdBytes);
}

std::string HelloUnwrap(const HelloSecret& secret, const std::string& key,
                        const std::string& payload) {
  if (HelloKeyIdOf(payload) != secret.key_id) {
    throw MakeError(error_code::kKeyInvalidated,
                    "The value was sealed with a Windows Hello key that no "
                    "longer exists (Windows Hello was reset). Delete it and "
                    "write it again.");
  }
  const std::string nonce = payload.substr(kHelloKeyIdBytes, kNonceBytes);
  const std::string tag = payload.substr(kHelloKeyIdBytes + kNonceBytes, kTagBytes);
  const std::string cipher =
      payload.substr(kHelloKeyIdBytes + kNonceBytes + kTagBytes);
  return AesGcmDecrypt(secret.aes_key, nonce, key, cipher, tag);
}

}  // namespace internal
}  // namespace crossvault_windows
