// Building blocks of vault.cpp. Not part of the plugin's interface.

#ifndef FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_VAULT_INTERNAL_H_
#define FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_VAULT_INTERNAL_H_

#include <windows.h>
#include <ncrypt.h>

#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "vault.h"

namespace crossvault_windows {
namespace internal {

// ---- Errors -------------------------------------------------------------

VaultError MakeError(const char* code, const std::string& message);
// `what` plus the system message for `status`.
VaultError StatusError(const char* code, const std::string& what,
                       int64_t status, const char* type);
VaultError Win32Error(const char* code, const std::string& what, DWORD error);

// Default code for a Win32 error from file or Credential Manager calls.
const char* CodeForWin32(DWORD error);
// Code for a CryptUnprotectData failure.
const char* CodeForUnprotect(DWORD error);
// Code for an NCrypt failure. `using_key`: the failure came from a
// decrypt with an existing key (so bad data or a lost key are possible).
const char* CodeForNcrypt(SECURITY_STATUS status, bool using_key);

// ---- Strings and hashing ------------------------------------------------

// Throws `code_on_error` for invalid UTF-8.
std::wstring Utf8ToWide(const std::string& utf8,
                        const char* code_on_error = error_code::kInvalidArgument);
// Throws `code_on_error` for unpaired surrogates.
std::string WideToUtf8(const std::wstring& wide,
                       const char* code_on_error = error_code::kDataCorrupted);
std::string Sha256Hex(const std::string& data);
// The 32 raw bytes.
std::string Sha256(const std::string& data);
void RandomBytes(void* buffer, size_t size);
void Wipe(std::string& secret);

// Wipes a secret buffer when it goes out of scope.
class ScopedWipe {
 public:
  explicit ScopedWipe(std::string& secret) : secret_(secret) {}
  ~ScopedWipe() { Wipe(secret_); }
  ScopedWipe(const ScopedWipe&) = delete;
  ScopedWipe& operator=(const ScopedWipe&) = delete;

 private:
  std::string& secret_;
};

// ---- Envelope (STORAGE_LAYOUT.md) ---------------------------------------

inline constexpr unsigned char kEnvelopeVersion = 0x01;
inline constexpr unsigned char kFlagTpmWrapped = 0x01;
inline constexpr unsigned char kFlagHelloWrapped = 0x02;

struct Envelope {
  bool tpm_wrapped = false;
  // Sealed with the store's Windows Hello key (requireAuthentication).
  bool hello_wrapped = false;
  std::string key;
  // The UTF-8 value, or the TPM payload when tpm_wrapped, sealed again as
  // the Hello payload when hello_wrapped.
  std::string payload;
};

std::string EncodeEnvelope(const Envelope& envelope);
Envelope DecodeEnvelope(const std::string& bytes);

// ---- DPAPI ---------------------------------------------------------------

std::string DpapiProtect(const std::string& plain, const std::string& entropy);
std::string DpapiUnprotect(const std::string& blob, const std::string& entropy);

// ---- Locks ---------------------------------------------------------------

// Serializes operations on one store: a process-wide mutex per directory and
// a LockFileEx lock on "<directory>\.lock" against other processes. Creates
// the directory.
class StoreLock {
 public:
  explicit StoreLock(const std::wstring& directory);
  ~StoreLock();
  StoreLock(const StoreLock&) = delete;
  StoreLock& operator=(const StoreLock&) = delete;

 private:
  std::unique_lock<std::mutex> process_lock_;
  HANDLE file_ = INVALID_HANDLE_VALUE;
};

// Serializes Credential Manager backend operations on one namespace: a
// process-wide mutex and a named mutex in the session.
class CredentialLock {
 public:
  explicit CredentialLock(const std::string& name_space);
  ~CredentialLock();
  CredentialLock(const CredentialLock&) = delete;
  CredentialLock& operator=(const CredentialLock&) = delete;

 private:
  std::unique_lock<std::mutex> process_lock_;
  HANDLE mutex_ = nullptr;
};

// How long a call waits for another process holding the same store.
inline constexpr DWORD kLockTimeoutMs = 10000;

// ---- DPAPI file store ----------------------------------------------------

// One file per item. Callers hold the StoreLock of the directory.
class FileStore {
 public:
  FileStore(std::wstring directory, std::string entropy);

  bool Exists(const std::string& key) const;
  // nullopt when there is no file. Throws when it cannot be read or
  // decrypted, or holds another key.
  std::optional<Envelope> Read(const std::string& key) const;
  void Write(const Envelope& envelope) const;
  void Remove(const std::string& key) const;

  struct Item {
    std::wstring file_name;
    std::optional<Envelope> envelope;  // set when it was decrypted
    std::optional<VaultError> error;   // set otherwise
  };
  // Every item file in the directory, decrypted.
  std::vector<Item> List() const;
  void RemoveFile(const std::wstring& file_name) const;
  // Removes leftover "*.tmp" files of interrupted writes.
  void RemoveTemporaryFiles() const;

 private:
  std::wstring PathOf(const std::wstring& file_name) const;
  Envelope Decrypt(const std::string& blob) const;

  std::wstring directory_;
  std::string entropy_;
};

// ---- Credential Manager --------------------------------------------------

struct CredentialItem {
  std::string key;
  std::wstring target;
  std::optional<std::string> value;  // set when decoded
  std::optional<VaultError> error;   // set otherwise
};

// Generic credentials "<namespace>:<key>" in the 1.x format.
class CredentialStore {
 public:
  explicit CredentialStore(const std::string& name_space);

  bool Exists(const std::string& key) const;
  // nullopt when there is none. Throws when it cannot be decoded.
  std::optional<std::string> Read(const std::string& key) const;
  // Writes "<namespace>:<key>" as UTF-16LE. Throws valueTooLarge over
  // CRED_MAX_CREDENTIAL_BLOB_SIZE bytes.
  void Write(const std::string& key, const std::string& value,
             DWORD persist) const;
  // Deletes the item under every legacy target name.
  void Remove(const std::string& key) const;
  void RemoveTarget(const std::wstring& target) const;
  // Every item of the namespace; a key found under several target prefixes
  // is listed once, from the most specific prefix.
  std::vector<CredentialItem> List(bool decode) const;

 private:
  std::vector<std::wstring> prefixes_;
};

// Decodes a 1.x credential: UTF-16LE, or (UserName "crossvault_tpm") RSA
// PKCS#1 v1.5 with the per-user key "CrossvaultTPMKey" of the Platform
// Crypto Provider over UTF-8.
std::string DecodeCredential(const CREDENTIALW& credential);

// ---- TPM -------------------------------------------------------------------

// A persisted RSA-2048 key in the Microsoft Platform Crypto Provider that
// wraps a random AES-256-GCM key per value.
class TpmKey {
 public:
  // create: make the key when it does not exist (writes). Otherwise a
  // missing key throws keyInvalidated.
  static std::unique_ptr<TpmKey> Open(const std::wstring& name, bool create);
  ~TpmKey();
  TpmKey(const TpmKey&) = delete;
  TpmKey& operator=(const TpmKey&) = delete;

  // Payload layout: u32 n | RSA-OAEP(SHA-256) of the AES key (n bytes) |
  // nonce (12) | tag (16) | ciphertext. AAD = the item key as UTF-8.
  std::string Wrap(const std::string& key, const std::string& value) const;
  std::string Unwrap(const std::string& key, const std::string& payload) const;

 private:
  TpmKey(NCRYPT_PROV_HANDLE provider, NCRYPT_KEY_HANDLE key);
  NCRYPT_PROV_HANDLE provider_;
  NCRYPT_KEY_HANDLE key_;
};

// AES-256-GCM. Throws dataCorrupted when the tag does not match.
std::string AesGcmEncrypt(const std::string& key, const std::string& nonce,
                          const std::string& aad, const std::string& plain,
                          std::string* tag);
std::string AesGcmDecrypt(const std::string& key, const std::string& nonce,
                          const std::string& aad, const std::string& cipher,
                          const std::string& tag);

// ---- Windows Hello -------------------------------------------------------

inline constexpr size_t kHelloKeyIdBytes = 8;

// Hello payload: key id (8) | nonce (12) | tag (16) | AES-256-GCM of
// `inner` under secret.aes_key. AAD = the item key as UTF-8.
std::string HelloWrap(const HelloSecret& secret, const std::string& key,
                      const std::string& inner);
// Throws keyInvalidated when another Hello key sealed it, dataCorrupted
// when it does not decrypt.
std::string HelloUnwrap(const HelloSecret& secret, const std::string& key,
                        const std::string& payload);
// The key id in a Hello payload; throws dataCorrupted when truncated.
std::string HelloKeyIdOf(const std::string& payload);

}  // namespace internal
}  // namespace crossvault_windows

#endif  // FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_VAULT_INTERNAL_H_
