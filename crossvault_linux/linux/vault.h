#ifndef CROSSVAULT_LINUX_VAULT_H_
#define CROSSVAULT_LINUX_VAULT_H_

// The storage layer: one request against the Secret Service through
// libsecret. See STORAGE_LAYOUT.md for the item layout.

#include <glib.h>

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace crossvault_linux {

// CrossvaultErrorCode wire names.
namespace error_code {
inline constexpr char kAuthFailed[] = "authFailed";
inline constexpr char kDeviceLocked[] = "deviceLocked";
inline constexpr char kKeystoreUnavailable[] = "keystoreUnavailable";
inline constexpr char kDataCorrupted[] = "dataCorrupted";
inline constexpr char kInvalidArgument[] = "invalidArgument";
inline constexpr char kUnknown[] = "unknown";
}  // namespace error_code

// Item schema and attribute names. A stable contract.
inline constexpr char kSchemaName[] = "io.alexmelnyk.crossvault";
inline constexpr char kAttributeStore[] = "store";
inline constexpr char kAttributeKey[] = "key";

// The collection used when the options name none.
inline constexpr char kDefaultCollection[] = "default";

// A failure reported to Dart as a CrossvaultException.
struct VaultError {
  std::string code;
  std::string message;
  std::optional<int64_t> native_status;  // GError code
  std::string native_type;               // GError domain
  std::vector<std::string> unreadable_keys;
};

struct StoreOptions {
  // The `store` attribute (LinuxOptions.prefix or the application ID).
  std::string store;
  // A collection alias (`default`, `session`) or a collection object path.
  std::string collection = kDefaultCollection;
};

enum class Method {
  kExistsKey,
  kGetValue,
  kSetValue,
  kDeleteValue,
  kReadAll,
  kDeleteAll,
  // flutter_secure_storage import (fss_linux.h).
  kFssReadAll,
  kFssDelete,
};

struct Request {
  Method method = Method::kGetValue;
  StoreOptions options;
  std::string key;
  // The value as UTF-8 bytes; may hold U+0000.
  std::string value;
  std::optional<std::string> key_prefix;
  // kFssReadAll, kFssDelete: flutter_secure_storage's application ID, and
  // the keys to delete.
  std::string fss_application_id;
  std::vector<std::string> fss_keys;
};

struct Response {
  enum class Kind { kNull, kBool, kBytes, kMap, kFss, kError };
  Kind kind = Kind::kNull;
  bool flag = false;
  std::string bytes;
  std::map<std::string, std::string> map;
  // kFss: `map` holds the values, `failures` the keys that cannot be read.
  std::map<std::string, VaultError> failures;
  VaultError error;
};

// Maps a GError to a VaultError. `what` describes the failed step and starts
// the message. Cancellation is authFailed, a locked item or collection is
// deviceLocked, an unreachable Secret Service is keystoreUnavailable, and
// anything else is `fallback`.
VaultError MapGError(const GError* error, const char* fallback,
                     const std::string& what);

// Whether `data` is valid UTF-8. Unlike g_utf8_validate, U+0000 is allowed.
bool IsValidUtf8(const std::string& data);

// Runs one request against the Secret Service and never throws. Blocks on
// D-Bus and, when a keyring must be unlocked, on the user's answer to the
// unlock prompt: call it on the worker thread only.
Response Execute(const Request& request);

}  // namespace crossvault_linux

#endif  // CROSSVAULT_LINUX_VAULT_H_
