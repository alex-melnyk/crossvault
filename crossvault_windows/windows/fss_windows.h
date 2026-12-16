// Reads and deletes flutter_secure_storage's Windows data for
// Crossvault.importFromFlutterSecureStorage. The formats are described in
// crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md.
#ifndef FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_FSS_WINDOWS_H_
#define FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_FSS_WINDOWS_H_

#include <map>
#include <optional>
#include <string>
#include <vector>

#include "vault.h"

namespace crossvault_windows {
namespace fss {

inline constexpr wchar_t kDataFileName[] = L"flutter_secure_storage.dat";
inline constexpr char kLegacyPrefixSuffix[] = "_VGhpcyBpcyB0aGUgcHJlZml4IGZv_";

struct Source {
  // Holds flutter_secure_storage.dat, and the 2.x ".secure" files.
  std::wstring directory;
  // Other directories where 2.x may have put ".secure" files.
  std::vector<std::wstring> legacy_directories;
  // "<BINARY_NAME>_VGhpcyBpcyB0aGUgcHJlZml4IGZv_" or the app's own; empty
  // skips the legacy formats.
  std::string legacy_prefix;
};

struct ReadResult {
  std::map<std::string, std::string> values;
  std::map<std::string, VaultError> failures;
};

// path_provider's getApplicationSupportDirectory() for this executable.
std::wstring PathProviderSupportDirectory();

// The directory flutter_secure_storage_windows' native code used for
// ".secure" files.
std::wstring NativeSupportDirectory();

// "<executable name>_VGhpcyBpcyB0aGUgcHJlZml4IGZv_".
std::string DefaultLegacyPrefix();

// The source of the method-channel arguments: `directory` and
// `legacy_prefix` are nullopt for the defaults.
Source MakeSource(const std::optional<std::wstring>& directory,
                  const std::optional<std::string>& legacy_prefix);

// Reads every value. Throws when the DPAPI file exists but cannot be read.
ReadResult Read(const Source& source);

// Removes `keys` from the DPAPI file, the ".secure" files and the
// credentials. Leaves the 2.x key credential in place.
void Delete(const Source& source, const std::vector<std::string>& keys);

namespace internal {

// path_provider's directory-name cleanup; nullopt when nothing is left.
std::optional<std::wstring> SanitizePathProviderName(const std::wstring& raw);

// The 2.x ".secure" file name for `prefix + key` (each UTF-8 byte widened
// as a signed char, as flutter_secure_storage_windows 2.x did).
std::wstring LegacyFileName(const std::string& prefixed_key);

// The inverse of LegacyFileName; nullopt for names it cannot produce.
std::optional<std::string> LegacyKeyOfFileName(const std::wstring& file_name);

// Decrypts a 2.x ".secure" file: nonce (12) | tag (16) | ciphertext, with
// AES-128-GCM over the value and a NUL byte.
std::string DecryptLegacyFile(const std::string& key, const std::string& blob);

// Encrypts like flutter_secure_storage_windows 2.x (for tests).
std::string EncryptLegacyFile(const std::string& key, const std::string& value);

// CryptProtectData / CryptUnprotectData without entropy, as
// flutter_secure_storage 9.x to 11.x.
std::string Protect(const std::string& plain);
std::string Unprotect(const std::string& blob);

}  // namespace internal

}  // namespace fss
}  // namespace crossvault_windows

#endif  // FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_FSS_WINDOWS_H_
