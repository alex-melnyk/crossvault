#include "fss_linux.h"

#include <gio/gio.h>
#include <libsecret/secret.h>

#include <cstring>
#include <memory>
#include <utility>

#include "fss_json.h"

namespace crossvault_linux {
namespace fss {

namespace {

VaultError Error(const char* code, std::string message) {
  VaultError error;
  error.code = code;
  error.message = std::move(message);
  return error;
}

struct Item {
  SecretItem* item;  // owned by the search result
  bool current_schema;
};

// The search result: every item with the application's `account`,
// whatever its xdg:schema (flutter_secure_storage_linux before 4.0 could
// write a wrong one), with secrets loaded and unlocked.
class Search {
 public:
  explicit Search(const std::string& application_id)
      : schema_name_(SchemaName(application_id)),
        account_(Account(application_id)) {
    GError* raw_error = nullptr;
    service_ = secret_service_get_sync(SECRET_SERVICE_OPEN_SESSION, nullptr,
                                       &raw_error);
    if (service_ == nullptr) {
      VaultError failure = MapGError(raw_error, error_code::kKeystoreUnavailable,
                                     "The Secret Service is not available");
      failure.code = error_code::kKeystoreUnavailable;
      if (raw_error != nullptr) g_error_free(raw_error);
      throw failure;
    }
    GHashTable* attributes = g_hash_table_new(g_str_hash, g_str_equal);
    g_hash_table_insert(attributes, const_cast<char*>("account"),
                        const_cast<char*>(account_.c_str()));
    found_ = secret_service_search_sync(
        service_, /*schema=*/nullptr, attributes,
        static_cast<SecretSearchFlags>(SECRET_SEARCH_ALL |
                                       SECRET_SEARCH_UNLOCK |
                                       SECRET_SEARCH_LOAD_SECRETS),
        nullptr, &raw_error);
    g_hash_table_unref(attributes);
    if (raw_error != nullptr) {
      VaultError failure = MapGError(raw_error, error_code::kUnknown,
                                     "Cannot search the keyring");
      g_error_free(raw_error);
      throw failure;
    }
    // Current-schema items first, as they win.
    for (int pass = 0; pass < 2; ++pass) {
      for (GList* node = found_; node != nullptr; node = node->next) {
        SecretItem* item = SECRET_ITEM(node->data);
        const bool current = IsCurrent(item);
        if (current == (pass == 0)) items_.push_back(Item{item, current});
      }
    }
  }

  ~Search() {
    g_list_free_full(found_, g_object_unref);
    if (service_ != nullptr) g_object_unref(service_);
  }

  Search(const Search&) = delete;
  Search& operator=(const Search&) = delete;

  const std::vector<Item>& items() const { return items_; }

  static std::optional<std::string> SecretOf(SecretItem* item) {
    SecretValue* value = secret_item_get_secret(item);
    if (value == nullptr) return std::nullopt;
    gsize length = 0;
    const gchar* data = secret_value_get(value, &length);
    std::string secret(data == nullptr ? "" : data, length);
    secret_value_unref(value);
    return secret;
  }

 private:
  bool IsCurrent(SecretItem* item) const {
    GHashTable* attributes = secret_item_get_attributes(item);
    if (attributes == nullptr) return false;
    const auto* schema = static_cast<const gchar*>(
        g_hash_table_lookup(attributes, "xdg:schema"));
    const bool current = schema != nullptr && schema_name_ == schema;
    g_hash_table_unref(attributes);
    return current;
  }

  std::string schema_name_;
  std::string account_;
  SecretService* service_ = nullptr;
  GList* found_ = nullptr;
  std::vector<Item> items_;
};

std::vector<ItemData> DataOf(const Search& search) {
  std::vector<ItemData> data;
  for (const auto& item : search.items()) {
    data.push_back(ItemData{item.current_schema, Search::SecretOf(item.item)});
  }
  return data;
}

}  // namespace

std::string SchemaName(const std::string& application_id) {
  return application_id + "/FlutterSecureStorage";
}

std::string Account(const std::string& application_id) {
  return application_id + ".secureStorage";
}

ReadResult Merge(const std::vector<ItemData>& items) {
  ReadResult result;
  bool any_object = false;
  for (int pass = 0; pass < 2; ++pass) {
    for (const auto& item : items) {
      if (item.current_schema != (pass == 0)) continue;
      if (!item.secret) {
        throw Error(error_code::kDeviceLocked,
                    "The flutter_secure_storage item is locked.");
      }
      const auto object = crossvault_fss_json::ParseObject(*item.secret);
      if (!object) continue;
      any_object = true;
      for (const auto& [key, value] : *object) {
        if (result.values.count(key) || result.failures.count(key)) continue;
        if (IsValidUtf8(key) && IsValidUtf8(value)) {
          result.values[key] = value;
        } else {
          result.failures[key] =
              Error(error_code::kDataCorrupted, "The value is not valid UTF-8.");
        }
      }
    }
  }
  if (!items.empty() && !any_object) {
    throw Error(error_code::kDataCorrupted,
                "The flutter_secure_storage item does not hold a JSON object.");
  }
  return result;
}

ReadResult Read(const std::string& application_id) {
  Search search(application_id);
  return Merge(DataOf(search));
}

void Delete(const std::string& application_id,
            const std::vector<std::string>& keys) {
  if (keys.empty()) return;
  Search search(application_id);
  for (const auto& item : search.items()) {
    const std::optional<std::string> secret = Search::SecretOf(item.item);
    if (!secret) {
      throw Error(error_code::kDeviceLocked,
                  "The flutter_secure_storage item is locked.");
    }
    auto object = crossvault_fss_json::ParseObject(*secret);
    if (!object) continue;
    size_t removed = 0;
    for (const auto& key : keys) removed += object->erase(key);
    if (removed == 0) continue;

    GError* raw_error = nullptr;
    gboolean ok;
    if (object->empty()) {
      ok = secret_item_delete_sync(item.item, nullptr, &raw_error);
    } else {
      const std::string json = crossvault_fss_json::SerializeObject(*object);
      SecretValue* value = secret_value_new(
          json.data(), static_cast<gssize>(json.size()), "text/plain");
      ok = secret_item_set_secret_sync(item.item, value, nullptr, &raw_error);
      secret_value_unref(value);
    }
    if (!ok || raw_error != nullptr) {
      VaultError failure =
          raw_error == nullptr
              ? Error(error_code::kAuthFailed,
                      "Changing the flutter_secure_storage item was refused "
                      "or cancelled.")
              : MapGError(raw_error, error_code::kUnknown,
                          "Cannot change the flutter_secure_storage item");
      if (raw_error != nullptr) g_error_free(raw_error);
      throw failure;
    }
  }
}

}  // namespace fss
}  // namespace crossvault_linux
