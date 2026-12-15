// Credential Manager items in the 1.x format, used by the
// credentialManager backend and by the migration into the file store.

#include <windows.h>
#include <ncrypt.h>
#include <wincred.h>

#include <cstring>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "vault_internal.h"

namespace crossvault_windows {
namespace internal {

namespace {

// 1.x wrote TPM-protected values with this UserName and key name.
constexpr wchar_t kLegacyTpmUserName[] = L"crossvault_tpm";
constexpr wchar_t kLegacyTpmKeyName[] = L"CrossvaultTPMKey";
constexpr wchar_t kUserName[] = L"crossvault";
constexpr wchar_t kComment[] = L"crossvault";

struct CredFreeDeleter {
  void operator()(void* p) const {
    if (p != nullptr) CredFree(p);
  }
};

// Decrypts a 1.x TPM value: RSA PKCS#1 v1.5 with the per-user persisted
// key "CrossvaultTPMKey" (1.x created it without NCRYPT_MACHINE_KEY_FLAG).
std::string LegacyTpmDecrypt(const BYTE* data, DWORD size) {
  NCRYPT_PROV_HANDLE provider = 0;
  SECURITY_STATUS status =
      NCryptOpenStorageProvider(&provider, MS_PLATFORM_CRYPTO_PROVIDER, 0);
  if (status != ERROR_SUCCESS) {
    throw StatusError(CodeForNcrypt(status, false),
                      "The TPM that protects this 1.x value is not available",
                      status, native_type::kHresult);
  }
  NCRYPT_KEY_HANDLE key = 0;
  status = NCryptOpenKey(provider, &key, kLegacyTpmKeyName, 0, NCRYPT_SILENT_FLAG);
  if (status != ERROR_SUCCESS) {
    NCryptFreeObject(provider);
    throw StatusError(CodeForNcrypt(status, true),
                      "Cannot open the 1.x TPM key CrossvaultTPMKey", status,
                      native_type::kHresult);
  }
  DWORD length = 0;
  status = NCryptDecrypt(key, const_cast<BYTE*>(data), size, nullptr, nullptr,
                         0, &length, NCRYPT_PAD_PKCS1_FLAG | NCRYPT_SILENT_FLAG);
  std::string plain;
  if (status == ERROR_SUCCESS) {
    plain.resize(length);
    status = NCryptDecrypt(key, const_cast<BYTE*>(data), size, nullptr,
                           reinterpret_cast<BYTE*>(plain.data()), length,
                           &length, NCRYPT_PAD_PKCS1_FLAG | NCRYPT_SILENT_FLAG);
    plain.resize(length);
  }
  NCryptFreeObject(key);
  NCryptFreeObject(provider);
  if (status != ERROR_SUCCESS) {
    Wipe(plain);
    throw StatusError(CodeForNcrypt(status, true),
                      "Cannot decrypt the 1.x TPM value", status,
                      native_type::kHresult);
  }
  // 1.x encrypted the UTF-8 bytes of the value.
  Utf8ToWide(plain, error_code::kDataCorrupted);
  return plain;
}

}  // namespace

std::string DecodeCredential(const CREDENTIALW& credential) {
  const std::wstring user = credential.UserName ? credential.UserName : L"";
  if (user == kLegacyTpmUserName) {
    return LegacyTpmDecrypt(credential.CredentialBlob,
                            credential.CredentialBlobSize);
  }
  if (credential.CredentialBlobSize % sizeof(wchar_t) != 0) {
    throw MakeError(error_code::kDataCorrupted,
                    "The credential is not UTF-16 text.");
  }
  std::wstring wide(credential.CredentialBlobSize / sizeof(wchar_t), L'\0');
  if (!wide.empty()) {
    memcpy(wide.data(), credential.CredentialBlob, credential.CredentialBlobSize);
  }
  std::string value = WideToUtf8(wide, error_code::kDataCorrupted);
  SecureZeroMemory(wide.data(), wide.size() * sizeof(wchar_t));
  return value;
}

CredentialStore::CredentialStore(const std::string& name_space)
    : prefixes_(LegacyTargetPrefixes(name_space)) {}

bool CredentialStore::Exists(const std::string& key) const {
  const std::wstring wide_key = Utf8ToWide(key);
  for (const auto& prefix : prefixes_) {
    const std::wstring target = prefix + wide_key;
    PCREDENTIALW raw = nullptr;
    if (CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &raw)) {
      CredFree(raw);
      return true;
    }
    const DWORD error = GetLastError();
    if (error != ERROR_NOT_FOUND) {
      throw Win32Error(CodeForWin32(error), "CredRead failed", error);
    }
  }
  return false;
}

std::optional<std::string> CredentialStore::Read(const std::string& key) const {
  const std::wstring wide_key = Utf8ToWide(key);
  for (const auto& prefix : prefixes_) {
    const std::wstring target = prefix + wide_key;
    PCREDENTIALW raw = nullptr;
    if (CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &raw)) {
      std::unique_ptr<CREDENTIALW, CredFreeDeleter> credential(raw);
      return DecodeCredential(*credential);
    }
    const DWORD error = GetLastError();
    if (error != ERROR_NOT_FOUND) {
      throw Win32Error(CodeForWin32(error), "CredRead failed", error);
    }
  }
  return std::nullopt;
}

void CredentialStore::Write(const std::string& key, const std::string& value,
                            DWORD persist) const {
  std::wstring wide_value = Utf8ToWide(value);
  const size_t bytes = wide_value.size() * sizeof(wchar_t);
  if (bytes > CRED_MAX_CREDENTIAL_BLOB_SIZE) {
    SecureZeroMemory(wide_value.data(), bytes);
    throw MakeError(
        error_code::kValueTooLarge,
        "The value takes " + std::to_string(bytes) +
            " bytes as UTF-16; Credential Manager holds at most " +
            std::to_string(CRED_MAX_CREDENTIAL_BLOB_SIZE) +
            ". Use WindowsStorageBackend.dpapiFile for larger values.");
  }
  std::wstring target = prefixes_.front() + Utf8ToWide(key);
  CREDENTIALW credential{};
  credential.Type = CRED_TYPE_GENERIC;
  credential.TargetName = target.data();
  credential.CredentialBlobSize = static_cast<DWORD>(bytes);
  credential.CredentialBlob =
      bytes == 0 ? nullptr : reinterpret_cast<BYTE*>(wide_value.data());
  credential.Persist = persist;
  credential.UserName = const_cast<wchar_t*>(kUserName);
  credential.Comment = const_cast<wchar_t*>(kComment);
  const BOOL ok = CredWriteW(&credential, 0);
  const DWORD error = ok ? ERROR_SUCCESS : GetLastError();
  SecureZeroMemory(wide_value.data(), bytes);
  if (!ok) {
    throw Win32Error(CodeForWin32(error), "CredWrite failed", error);
  }
}

void CredentialStore::RemoveTarget(const std::wstring& target) const {
  if (CredDeleteW(target.c_str(), CRED_TYPE_GENERIC, 0)) return;
  const DWORD error = GetLastError();
  if (error != ERROR_NOT_FOUND) {
    throw Win32Error(CodeForWin32(error), "CredDelete failed", error);
  }
}

void CredentialStore::Remove(const std::string& key) const {
  const std::wstring wide_key = Utf8ToWide(key);
  for (const auto& prefix : prefixes_) RemoveTarget(prefix + wide_key);
}

std::vector<CredentialItem> CredentialStore::List(bool decode) const {
  std::vector<CredentialItem> items;
  std::set<std::wstring> seen;  // lower-case keys; targets ignore case
  for (const auto& prefix : prefixes_) {
    const std::wstring filter = prefix + L"*";
    DWORD count = 0;
    PCREDENTIALW* raw = nullptr;
    if (!CredEnumerateW(filter.c_str(), 0, &count, &raw)) {
      const DWORD error = GetLastError();
      if (error == ERROR_NOT_FOUND) continue;
      throw Win32Error(CodeForWin32(error), "CredEnumerate failed", error);
    }
    std::unique_ptr<PCREDENTIALW, CredFreeDeleter> credentials(raw);
    for (DWORD i = 0; i < count; ++i) {
      const CREDENTIALW& credential = *raw[i];
      if (credential.Type != CRED_TYPE_GENERIC || credential.TargetName == nullptr) {
        continue;
      }
      const std::wstring target = credential.TargetName;
      if (target.size() <= prefix.size() ||
          CompareStringOrdinal(target.c_str(), static_cast<int>(prefix.size()),
                               prefix.c_str(), static_cast<int>(prefix.size()),
                               TRUE) != CSTR_EQUAL) {
        continue;
      }
      std::wstring wide_key = target.substr(prefix.size());
      std::wstring folded = wide_key;
      CharLowerBuffW(folded.data(), static_cast<DWORD>(folded.size()));
      if (!seen.insert(folded).second) continue;
      CredentialItem item;
      item.target = target;
      try {
        item.key = WideToUtf8(wide_key, error_code::kDataCorrupted);
      } catch (const VaultError&) {
        continue;  // not a key crossvault could have written
      }
      if (decode) {
        try {
          item.value = DecodeCredential(credential);
        } catch (const VaultError& error) {
          item.error = error;
        }
      }
      items.push_back(std::move(item));
    }
  }
  return items;
}

}  // namespace internal
}  // namespace crossvault_windows
