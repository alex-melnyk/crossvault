// TPM protection: a per-app, per-namespace RSA key in the Microsoft
// Platform Crypto Provider wraps a random AES-256-GCM key for every value.

#include <windows.h>
#include <bcrypt.h>
#include <ncrypt.h>

#include <memory>
#include <string>

#include "vault_internal.h"

namespace crossvault_windows {
namespace internal {

namespace {

constexpr size_t kAesKeyBytes = 32;
constexpr size_t kNonceBytes = 12;
constexpr size_t kTagBytes = 16;
constexpr DWORD kRsaBits = 2048;
// STATUS_AUTH_TAG_MISMATCH; ntstatus.h clashes with windows.h.
constexpr NTSTATUS kStatusAuthTagMismatch = static_cast<NTSTATUS>(0xC000A002L);

BCRYPT_OAEP_PADDING_INFO OaepSha256() {
  BCRYPT_OAEP_PADDING_INFO info{};
  info.pszAlgId = BCRYPT_SHA256_ALGORITHM;
  return info;
}

VaultError NcryptError(SECURITY_STATUS status, bool using_key,
                       const std::string& what) {
  return StatusError(CodeForNcrypt(status, using_key), what, status,
                     native_type::kHresult);
}

class AesKey {
 public:
  explicit AesKey(const std::string& key) {
    NTSTATUS status = BCryptGenerateSymmetricKey(
        BCRYPT_AES_GCM_ALG_HANDLE, &handle_, nullptr, 0,
        reinterpret_cast<PUCHAR>(const_cast<char*>(key.data())),
        static_cast<ULONG>(key.size()), 0);
    if (!BCRYPT_SUCCESS(status)) {
      throw StatusError(error_code::kUnknown, "Cannot create the AES key",
                        status, native_type::kNtStatus);
    }
  }
  ~AesKey() { BCryptDestroyKey(handle_); }
  AesKey(const AesKey&) = delete;
  AesKey& operator=(const AesKey&) = delete;
  BCRYPT_KEY_HANDLE get() const { return handle_; }

 private:
  BCRYPT_KEY_HANDLE handle_ = nullptr;
};

void AppendU32(std::string& out, uint32_t value) {
  for (int i = 0; i < 4; ++i) out.push_back(static_cast<char>((value >> (8 * i)) & 0xFF));
}

}  // namespace

std::string AesGcmEncrypt(const std::string& key, const std::string& nonce,
                          const std::string& aad, const std::string& plain,
                          std::string* tag) {
  AesKey aes(key);
  tag->assign(kTagBytes, '\0');
  BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
  BCRYPT_INIT_AUTH_MODE_INFO(info);
  info.pbNonce = reinterpret_cast<PUCHAR>(const_cast<char*>(nonce.data()));
  info.cbNonce = static_cast<ULONG>(nonce.size());
  info.pbAuthData = reinterpret_cast<PUCHAR>(const_cast<char*>(aad.data()));
  info.cbAuthData = static_cast<ULONG>(aad.size());
  info.pbTag = reinterpret_cast<PUCHAR>(tag->data());
  info.cbTag = static_cast<ULONG>(tag->size());
  std::string cipher(plain.size(), '\0');
  UCHAR empty = 0;
  ULONG written = 0;
  const NTSTATUS status = BCryptEncrypt(
      aes.get(),
      plain.empty() ? &empty
                    : reinterpret_cast<PUCHAR>(const_cast<char*>(plain.data())),
      static_cast<ULONG>(plain.size()), &info, nullptr, 0,
      cipher.empty() ? &empty : reinterpret_cast<PUCHAR>(cipher.data()),
      static_cast<ULONG>(cipher.size()), &written, 0);
  if (!BCRYPT_SUCCESS(status)) {
    throw StatusError(error_code::kUnknown, "AES-GCM encryption failed", status,
                      native_type::kNtStatus);
  }
  cipher.resize(written);
  return cipher;
}

std::string AesGcmDecrypt(const std::string& key, const std::string& nonce,
                          const std::string& aad, const std::string& cipher,
                          const std::string& tag) {
  AesKey aes(key);
  BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
  BCRYPT_INIT_AUTH_MODE_INFO(info);
  info.pbNonce = reinterpret_cast<PUCHAR>(const_cast<char*>(nonce.data()));
  info.cbNonce = static_cast<ULONG>(nonce.size());
  info.pbAuthData = reinterpret_cast<PUCHAR>(const_cast<char*>(aad.data()));
  info.cbAuthData = static_cast<ULONG>(aad.size());
  info.pbTag = reinterpret_cast<PUCHAR>(const_cast<char*>(tag.data()));
  info.cbTag = static_cast<ULONG>(tag.size());
  std::string plain(cipher.size(), '\0');
  UCHAR empty = 0;
  ULONG written = 0;
  const NTSTATUS status = BCryptDecrypt(
      aes.get(),
      cipher.empty() ? &empty
                     : reinterpret_cast<PUCHAR>(const_cast<char*>(cipher.data())),
      static_cast<ULONG>(cipher.size()), &info, nullptr, 0,
      plain.empty() ? &empty : reinterpret_cast<PUCHAR>(plain.data()),
      static_cast<ULONG>(plain.size()), &written, 0);
  if (!BCRYPT_SUCCESS(status)) {
    Wipe(plain);
    throw StatusError(status == kStatusAuthTagMismatch
                          ? error_code::kDataCorrupted
                          : error_code::kUnknown,
                      "AES-GCM decryption failed", status,
                      native_type::kNtStatus);
  }
  plain.resize(written);
  return plain;
}

TpmKey::TpmKey(NCRYPT_PROV_HANDLE provider, NCRYPT_KEY_HANDLE key)
    : provider_(provider), key_(key) {}

TpmKey::~TpmKey() {
  NCryptFreeObject(key_);
  NCryptFreeObject(provider_);
}

std::unique_ptr<TpmKey> TpmKey::Open(const std::wstring& name, bool create) {
  NCRYPT_PROV_HANDLE provider = 0;
  SECURITY_STATUS status =
      NCryptOpenStorageProvider(&provider, MS_PLATFORM_CRYPTO_PROVIDER, 0);
  if (status != ERROR_SUCCESS) {
    throw NcryptError(status, false, "The TPM is not available");
  }
  NCRYPT_KEY_HANDLE key = 0;
  status = NCryptOpenKey(provider, &key, name.c_str(), 0, NCRYPT_SILENT_FLAG);
  if (status == NTE_BAD_KEYSET && create) {
    status = NCryptCreatePersistedKey(provider, &key, BCRYPT_RSA_ALGORITHM,
                                      name.c_str(), 0, 0);
    if (status == ERROR_SUCCESS) {
      DWORD bits = kRsaBits;
      DWORD usage = NCRYPT_ALLOW_DECRYPT_FLAG;
      status = NCryptSetProperty(key, NCRYPT_LENGTH_PROPERTY,
                                 reinterpret_cast<PBYTE>(&bits), sizeof(bits), 0);
      if (status == ERROR_SUCCESS) {
        status = NCryptSetProperty(key, NCRYPT_KEY_USAGE_PROPERTY,
                                   reinterpret_cast<PBYTE>(&usage),
                                   sizeof(usage), 0);
      }
      if (status == ERROR_SUCCESS) {
        status = NCryptFinalizeKey(key, NCRYPT_SILENT_FLAG);
      }
      if (status != ERROR_SUCCESS) {
        NCryptFreeObject(key);
        key = 0;
        if (status == NTE_EXISTS) {
          // Created meanwhile by another process.
          status = NCryptOpenKey(provider, &key, name.c_str(), 0,
                                 NCRYPT_SILENT_FLAG);
        }
      }
    }
    if (status != ERROR_SUCCESS) {
      NCryptFreeObject(provider);
      throw NcryptError(status, false, "Cannot create the TPM key");
    }
  } else if (status != ERROR_SUCCESS) {
    NCryptFreeObject(provider);
    if (status == NTE_BAD_KEYSET) {
      throw StatusError(error_code::kKeyInvalidated,
                        "The TPM key of this store no longer exists", status,
                        native_type::kHresult);
    }
    throw NcryptError(status, true, "Cannot open the TPM key");
  }
  return std::unique_ptr<TpmKey>(new TpmKey(provider, key));
}

std::string TpmKey::Wrap(const std::string& key, const std::string& value) const {
  std::string aes_key(kAesKeyBytes, '\0');
  std::string nonce(kNonceBytes, '\0');
  RandomBytes(aes_key.data(), aes_key.size());
  RandomBytes(nonce.data(), nonce.size());
  ScopedWipe wipe_aes_key(aes_key);

  BCRYPT_OAEP_PADDING_INFO oaep = OaepSha256();
  DWORD length = 0;
  SECURITY_STATUS status =
      NCryptEncrypt(key_, reinterpret_cast<PBYTE>(aes_key.data()),
                    static_cast<DWORD>(aes_key.size()), &oaep, nullptr, 0,
                    &length, NCRYPT_PAD_OAEP_FLAG | NCRYPT_SILENT_FLAG);
  std::string wrapped;
  if (status == ERROR_SUCCESS) {
    wrapped.resize(length);
    status = NCryptEncrypt(key_, reinterpret_cast<PBYTE>(aes_key.data()),
                           static_cast<DWORD>(aes_key.size()), &oaep,
                           reinterpret_cast<PBYTE>(wrapped.data()), length,
                           &length, NCRYPT_PAD_OAEP_FLAG | NCRYPT_SILENT_FLAG);
    wrapped.resize(length);
  }
  if (status != ERROR_SUCCESS) {
    throw NcryptError(status, false, "TPM key wrapping failed");
  }

  std::string tag;
  const std::string cipher = AesGcmEncrypt(aes_key, nonce, key, value, &tag);
  std::string payload;
  payload.reserve(4 + wrapped.size() + nonce.size() + tag.size() + cipher.size());
  AppendU32(payload, static_cast<uint32_t>(wrapped.size()));
  payload += wrapped;
  payload += nonce;
  payload += tag;
  payload += cipher;
  return payload;
}

std::string TpmKey::Unwrap(const std::string& key,
                           const std::string& payload) const {
  if (payload.size() < 4) {
    throw MakeError(error_code::kDataCorrupted, "TPM payload is truncated.");
  }
  uint32_t wrapped_length = 0;
  for (int i = 0; i < 4; ++i) {
    wrapped_length |=
        static_cast<uint32_t>(static_cast<unsigned char>(payload[i])) << (8 * i);
  }
  if (wrapped_length == 0 ||
      payload.size() - 4 < static_cast<size_t>(wrapped_length) + kNonceBytes + kTagBytes) {
    throw MakeError(error_code::kDataCorrupted, "TPM payload is truncated.");
  }
  std::string wrapped = payload.substr(4, wrapped_length);
  size_t offset = 4 + wrapped_length;
  const std::string nonce = payload.substr(offset, kNonceBytes);
  offset += kNonceBytes;
  const std::string tag = payload.substr(offset, kTagBytes);
  offset += kTagBytes;
  const std::string cipher = payload.substr(offset);

  BCRYPT_OAEP_PADDING_INFO oaep = OaepSha256();
  std::string aes_key(512, '\0');
  DWORD length = 0;
  const SECURITY_STATUS status = NCryptDecrypt(
      key_, reinterpret_cast<PBYTE>(wrapped.data()),
      static_cast<DWORD>(wrapped.size()), &oaep,
      reinterpret_cast<PBYTE>(aes_key.data()), static_cast<DWORD>(aes_key.size()),
      &length, NCRYPT_PAD_OAEP_FLAG | NCRYPT_SILENT_FLAG);
  if (status != ERROR_SUCCESS) {
    Wipe(aes_key);
    throw NcryptError(status, true, "TPM key unwrapping failed");
  }
  aes_key.resize(length);
  ScopedWipe wipe_aes_key(aes_key);
  if (aes_key.size() != kAesKeyBytes) {
    throw MakeError(error_code::kDataCorrupted,
                    "TPM payload holds a key of the wrong size.");
  }
  return AesGcmDecrypt(aes_key, nonce, key, cipher, tag);
}

}  // namespace internal

bool IsTpmAvailable() {
  NCRYPT_PROV_HANDLE provider = 0;
  if (NCryptOpenStorageProvider(&provider, MS_PLATFORM_CRYPTO_PROVIDER, 0) !=
      ERROR_SUCCESS) {
    return false;
  }
  // Asks the TPM itself; fails without a usable TPM.
  wchar_t platform[256];
  DWORD size = 0;
  const SECURITY_STATUS status =
      NCryptGetProperty(provider, NCRYPT_PCP_PLATFORM_TYPE_PROPERTY,
                        reinterpret_cast<PBYTE>(platform), sizeof(platform),
                        &size, 0);
  NCryptFreeObject(provider);
  return status == ERROR_SUCCESS;
}

bool DeleteTpmKey(const std::wstring& name) {
  NCRYPT_PROV_HANDLE provider = 0;
  if (NCryptOpenStorageProvider(&provider, MS_PLATFORM_CRYPTO_PROVIDER, 0) !=
      ERROR_SUCCESS) {
    return false;
  }
  NCRYPT_KEY_HANDLE key = 0;
  bool deleted = false;
  if (NCryptOpenKey(provider, &key, name.c_str(), 0, NCRYPT_SILENT_FLAG) ==
      ERROR_SUCCESS) {
    // NCryptDeleteKey frees the handle on success. The platform provider
    // rejects NCRYPT_SILENT_FLAG here with NTE_BAD_FLAGS.
    if (NCryptDeleteKey(key, 0) == ERROR_SUCCESS) {
      deleted = true;
    } else {
      NCryptFreeObject(key);
    }
  }
  NCryptFreeObject(provider);
  return deleted;
}

}  // namespace crossvault_windows
