// Storage operations of crossvault on Windows.
//
// This layer has no Flutter dependency. The plugin parses the channel
// arguments into StoreOptions and calls the functions below; the unit tests
// call them directly. The on-disk format is the stable contract in
// crossvault/STORAGE_LAYOUT.md.

#ifndef FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_VAULT_H_
#define FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_VAULT_H_

#include <windows.h>
#include <wincred.h>

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace crossvault_windows {

// CrossvaultErrorCode wire names (crossvault_platform_interface).
namespace error_code {
inline constexpr const char* kItemNotFound = "itemNotFound";
inline constexpr const char* kKeystoreUnavailable = "keystoreUnavailable";
inline constexpr const char* kKeyInvalidated = "keyInvalidated";
inline constexpr const char* kDataCorrupted = "dataCorrupted";
inline constexpr const char* kStorageFull = "storageFull";
inline constexpr const char* kValueTooLarge = "valueTooLarge";
inline constexpr const char* kInvalidArgument = "invalidArgument";
inline constexpr const char* kUnsupported = "unsupported";
inline constexpr const char* kUnknown = "unknown";
}  // namespace error_code

// Values of CrossvaultChannel.detailNativeType.
namespace native_type {
inline constexpr const char* kWin32 = "Win32";
inline constexpr const char* kHresult = "HRESULT";
inline constexpr const char* kNtStatus = "NTSTATUS";
}  // namespace native_type

// A failure reported to Dart as a CrossvaultException.
//
// Thrown by every function in this header. It does not derive from
// std::exception because Flutter plugins build with _HAS_EXCEPTIONS=0.
struct VaultError {
  std::string code;
  std::string message;
  std::optional<int64_t> native_status;
  std::string native_type;
  std::vector<std::string> unreadable_keys;
};

enum class Backend { kDpapiFile, kCredentialManager };

struct StoreOptions {
  // WindowsOptions.prefix, sent as `namespace`.
  std::string name_space = "crossvault";
  Backend backend = Backend::kDpapiFile;
  bool migrate_from_credential_manager = true;
  // Base directory; empty means the default under %LOCALAPPDATA%.
  std::wstring storage_directory;
  // CRED_PERSIST_* (Credential Manager backend only).
  DWORD persist = CRED_PERSIST_LOCAL_MACHINE;
  bool use_tpm = false;
  // Application identity for the default directory and the TPM key name.
  // Empty means AppId(). Tests set it.
  std::wstring app_id;
};

// Largest value setValue accepts for the DPAPI file backend (bytes of
// UTF-8). Far above what a method-channel call should carry.
inline constexpr size_t kMaxValueBytes = 128u * 1024u * 1024u;

// Throws invalidArgument for an empty key, a key with control characters or
// invalid UTF-8.
void ValidateKey(const std::string& key);

// Throws invalidArgument for options that cannot be used.
void ValidateOptions(const StoreOptions& options);

bool ExistsKey(const StoreOptions& options, const std::string& key);
std::optional<std::string> GetValue(const StoreOptions& options,
                                    const std::string& key);
void SetValue(const StoreOptions& options, const std::string& key,
              const std::string& value);
void DeleteValue(const StoreOptions& options, const std::string& key);
std::map<std::string, std::string> ReadAll(
    const StoreOptions& options, const std::optional<std::string>& prefix);
void DeleteAll(const StoreOptions& options,
               const std::optional<std::string>& prefix);

// "<CompanyName>\<ProductName>" from the executable's version resource, or
// the executable name without extension when either is missing.
std::wstring AppId();

// The store directory: "<base directory>\<namespace>".
std::wstring StoreDirectory(const StoreOptions& options);

// "<lowercase hex SHA-256 of the UTF-8 key>.cvlt".
std::wstring ItemFileName(const std::string& key);

// DPAPI entropy: UTF-8 of "crossvault:<namespace>".
std::string StoreEntropy(const StoreOptions& options);

// Name of the persisted TPM key: "crossvault:<app id>:<namespace>".
std::wstring TpmKeyName(const StoreOptions& options);

// Target-name prefixes of 1.x Credential Manager items for a namespace,
// most specific first: "<namespace>:" and, for the default namespace
// "crossvault", also "io.alexmelnyk.crossvault:" (what 1.x used when the app
// passed no WindowsOptions).
std::vector<std::wstring> LegacyTargetPrefixes(const std::string& name_space);

// Whether the Microsoft Platform Crypto Provider can create and use keys.
bool IsTpmAvailable();

// Deletes a persisted TPM key. Returns false when it does not exist.
bool DeleteTpmKey(const std::wstring& name);

}  // namespace crossvault_windows

#endif  // FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_VAULT_H_
