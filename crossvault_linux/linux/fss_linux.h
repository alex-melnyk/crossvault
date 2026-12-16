// Reads and deletes flutter_secure_storage's Linux data for
// Crossvault.importFromFlutterSecureStorage. The format is described in
// crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md.
#ifndef CROSSVAULT_LINUX_FSS_LINUX_H_
#define CROSSVAULT_LINUX_FSS_LINUX_H_

#include <map>
#include <optional>
#include <string>
#include <vector>

#include "vault.h"

namespace crossvault_linux {
namespace fss {

// "<application id>/FlutterSecureStorage": the item label and schema name.
std::string SchemaName(const std::string& application_id);

// "<application id>.secureStorage": the `account` attribute.
std::string Account(const std::string& application_id);

struct ReadResult {
  std::map<std::string, std::string> values;
  std::map<std::string, VaultError> failures;
};

// One Secret Service item of flutter_secure_storage.
struct ItemData {
  // Whether its xdg:schema is SchemaName(); such items win.
  bool current_schema = false;
  // The secret; nullopt when it is still locked.
  std::optional<std::string> secret;
};

// Merges the JSON objects of `items`; the current-schema items win, then
// the order of `items`. Throws deviceLocked for a locked item and
// dataCorrupted when no item holds a JSON object.
ReadResult Merge(const std::vector<ItemData>& items);

// Reads every value of the application's items. Blocks on D-Bus and on the
// keyring's unlock prompt: call it on the worker thread only.
ReadResult Read(const std::string& application_id);

// Removes `keys` from every item; an item left empty is deleted.
void Delete(const std::string& application_id,
            const std::vector<std::string>& keys);

}  // namespace fss
}  // namespace crossvault_linux

#endif  // CROSSVAULT_LINUX_FSS_LINUX_H_
