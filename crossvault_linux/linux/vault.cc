#include "vault.h"

#include "fss_linux.h"

#include <gio/gio.h>
#include <libsecret/secret.h>

#include <exception>
#include <memory>
#include <utility>

namespace crossvault_linux {

namespace {

struct ObjectUnref {
  void operator()(gpointer object) const {
    if (object != nullptr) g_object_unref(object);
  }
};
template <typename T>
using ObjectPtr = std::unique_ptr<T, ObjectUnref>;

struct ErrorFree {
  void operator()(GError* error) const {
    if (error != nullptr) g_error_free(error);
  }
};
using ErrorPtr = std::unique_ptr<GError, ErrorFree>;

struct ValueUnref {
  void operator()(SecretValue* value) const {
    if (value != nullptr) secret_value_unref(value);
  }
};
using ValuePtr = std::unique_ptr<SecretValue, ValueUnref>;

struct HashTableUnref {
  void operator()(GHashTable* table) const {
    if (table != nullptr) g_hash_table_unref(table);
  }
};
using HashTablePtr = std::unique_ptr<GHashTable, HashTableUnref>;

const SecretSchema* Schema() {
  static const SecretSchema schema = {
      kSchemaName,
      SECRET_SCHEMA_NONE,
      {
          {kAttributeStore, SECRET_SCHEMA_ATTRIBUTE_STRING},
          {kAttributeKey, SECRET_SCHEMA_ATTRIBUTE_STRING},
          {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING},
      },
  };
  return &schema;
}

// Errors that mean the Secret Service (or the session bus) cannot be
// reached: no bus, no service owning org.freedesktop.secrets, a sandbox
// that does not allow the name, or a service that stopped answering.
bool IsServiceUnavailable(const GError* error) {
  if (error->domain == G_DBUS_ERROR) {
    switch (error->code) {
      case G_DBUS_ERROR_SERVICE_UNKNOWN:
      case G_DBUS_ERROR_NAME_HAS_NO_OWNER:
      case G_DBUS_ERROR_NO_SERVER:
      case G_DBUS_ERROR_DISCONNECTED:
      case G_DBUS_ERROR_NO_REPLY:
      case G_DBUS_ERROR_TIMEOUT:
      case G_DBUS_ERROR_TIMED_OUT:
      case G_DBUS_ERROR_ACCESS_DENIED:
      case G_DBUS_ERROR_BAD_ADDRESS:
      case G_DBUS_ERROR_SPAWN_EXEC_FAILED:
      case G_DBUS_ERROR_SPAWN_FORK_FAILED:
      case G_DBUS_ERROR_SPAWN_CHILD_EXITED:
      case G_DBUS_ERROR_SPAWN_CHILD_SIGNALED:
      case G_DBUS_ERROR_SPAWN_FAILED:
      case G_DBUS_ERROR_SPAWN_SETUP_FAILED:
      case G_DBUS_ERROR_SPAWN_CONFIG_INVALID:
      case G_DBUS_ERROR_SPAWN_SERVICE_INVALID:
      case G_DBUS_ERROR_SPAWN_SERVICE_NOT_FOUND:
      case G_DBUS_ERROR_SPAWN_PERMISSIONS_INVALID:
      case G_DBUS_ERROR_SPAWN_FILE_INVALID:
      case G_DBUS_ERROR_SPAWN_NO_MEMORY:
        return true;
      default:
        return false;
    }
  }
  if (error->domain == G_IO_ERROR) {
    switch (error->code) {
      case G_IO_ERROR_NOT_FOUND:
      case G_IO_ERROR_CLOSED:
      case G_IO_ERROR_TIMED_OUT:
      case G_IO_ERROR_CONNECTION_REFUSED:
      case G_IO_ERROR_BROKEN_PIPE:
        return true;
      default:
        return false;
    }
  }
  return error->domain == G_SPAWN_ERROR;
}

bool IsMissingObject(const GError* error) {
  return g_error_matches(error, SECRET_ERROR, SECRET_ERROR_NO_SUCH_OBJECT) ||
         g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_OBJECT) ||
         g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD);
}

VaultError Error(const char* code, std::string message) {
  VaultError error;
  error.code = code;
  error.message = std::move(message);
  return error;
}

bool HasPrefix(const std::string& key,
               const std::optional<std::string>& prefix) {
  return !prefix || key.compare(0, prefix->size(), *prefix) == 0;
}

std::string AttributeOf(SecretItem* item, const char* name) {
  HashTablePtr attributes(secret_item_get_attributes(item));
  if (!attributes) return std::string();
  const auto* value = static_cast<const gchar*>(
      g_hash_table_lookup(attributes.get(), name));
  return value == nullptr ? std::string() : std::string(value);
}

// The secret of an item whose secret was loaded, as validated UTF-8.
std::optional<std::string> SecretOf(SecretItem* item) {
  ValuePtr value(secret_item_get_secret(item));
  if (!value) return std::nullopt;
  gsize length = 0;
  const gchar* data = secret_value_get(value.get(), &length);
  return std::string(data == nullptr ? "" : data, length);
}

// One request: a Secret Service connection, the collection of the store and
// the items of the store in it.
class Session {
 public:
  explicit Session(const StoreOptions& options) : options_(options) {
    GError* raw_error = nullptr;
    service_.reset(secret_service_open_sync(SECRET_TYPE_SERVICE, nullptr,
                                            SECRET_SERVICE_OPEN_SESSION,
                                            nullptr, &raw_error));
    ErrorPtr error(raw_error);
    if (!service_) {
      VaultError failure =
          MapGError(error.get(), error_code::kKeystoreUnavailable,
                    "The Secret Service is not available");
      failure.code = error_code::kKeystoreUnavailable;
      throw failure;
    }
  }

  // The collection of the store, or nullptr when it does not exist. With
  // `create`, a missing `default` collection is created (the service may ask
  // the user for a keyring password); any other missing collection is an
  // invalid option.
  SecretCollection* Collection(bool create) {
    if (collection_) return collection_.get();
    const std::string& name = options_.collection;
    GError* raw_error = nullptr;
    SecretCollection* found = nullptr;
    if (!name.empty() && name[0] == '/') {
      // libsecret's stable API has no lookup by path: list the collections.
      if (secret_service_load_collections_sync(service_.get(), nullptr,
                                               &raw_error)) {
        GList* collections = secret_service_get_collections(service_.get());
        for (GList* node = collections; node != nullptr; node = node->next) {
          if (name == g_dbus_proxy_get_object_path(G_DBUS_PROXY(node->data))) {
            found = SECRET_COLLECTION(g_object_ref(node->data));
            break;
          }
        }
        g_list_free_full(collections, g_object_unref);
      }
    } else {
      found = secret_collection_for_alias_sync(service_.get(), name.c_str(),
                                               SECRET_COLLECTION_NONE, nullptr,
                                               &raw_error);
    }
    ErrorPtr error(raw_error);
    if (error) {
      throw MapGError(error.get(), error_code::kUnknown,
                      "Cannot open the collection '" + name + "'");
    }
    if (found == nullptr && create) {
      if (name != kDefaultCollection) {
        throw Error(error_code::kInvalidArgument,
                    "The Secret Service has no collection '" + name + "'.");
      }
      found = secret_collection_create_sync(
          service_.get(), "Default keyring", SECRET_COLLECTION_DEFAULT,
          SECRET_COLLECTION_CREATE_NONE, nullptr, &raw_error);
      error.reset(raw_error);
      if (found == nullptr) {
        if (!error) {
          throw Error(error_code::kAuthFailed,
                      "Creating the default keyring was refused or "
                      "cancelled.");
        }
        throw MapGError(error.get(), error_code::kUnknown,
                        "Cannot create the default keyring");
      }
    }
    collection_.reset(found);
    return found;
  }

  // Unlocks the collection, which shows the service's unlock prompt when it
  // is locked.
  void Unlock() {
    SecretCollection* collection = collection_.get();
    if (!secret_collection_get_locked(collection)) return;
    GList objects = {};
    objects.data = collection;
    GList* unlocked = nullptr;
    GError* raw_error = nullptr;
    const gint count = secret_service_unlock_sync(
        service_.get(), &objects, nullptr, &unlocked, &raw_error);
    g_list_free_full(unlocked, g_object_unref);
    ErrorPtr error(raw_error);
    if (error) {
      throw MapGError(error.get(), error_code::kDeviceLocked,
                      "The keyring is locked and could not be unlocked");
    }
    if (count <= 0) {
      throw Error(error_code::kAuthFailed,
                  "The keyring is locked and the unlock prompt was refused "
                  "or cancelled.");
    }
  }

  // Items of the store, all of them or those of one key. Attributes are
  // readable in a locked collection, so this never prompts.
  std::vector<ObjectPtr<SecretItem>> Search(const std::string* key) {
    HashTablePtr attributes(g_hash_table_new(g_str_hash, g_str_equal));
    g_hash_table_insert(attributes.get(), const_cast<char*>(kAttributeStore),
                        const_cast<char*>(options_.store.c_str()));
    if (key != nullptr) {
      g_hash_table_insert(attributes.get(), const_cast<char*>(kAttributeKey),
                          const_cast<char*>(key->c_str()));
    }
    GError* raw_error = nullptr;
    GList* found = secret_collection_search_sync(
        collection_.get(), Schema(), attributes.get(), SECRET_SEARCH_ALL,
        nullptr, &raw_error);
    ErrorPtr error(raw_error);
    if (error) {
      throw MapGError(error.get(), error_code::kUnknown,
                      "Cannot search the keyring");
    }
    std::vector<ObjectPtr<SecretItem>> items;
    for (GList* node = found; node != nullptr; node = node->next) {
      items.emplace_back(SECRET_ITEM(node->data));
    }
    g_list_free(found);
    return items;
  }

  // Loads the secrets of `items` in one call.
  void LoadSecrets(const std::vector<SecretItem*>& items) {
    GList* list = nullptr;
    for (auto it = items.rbegin(); it != items.rend(); ++it) {
      list = g_list_prepend(list, *it);
    }
    GError* raw_error = nullptr;
    const gboolean loaded =
        secret_item_load_secrets_sync(list, nullptr, &raw_error);
    g_list_free(list);
    ErrorPtr error(raw_error);
    if (!loaded || error) {
      throw MapGError(error.get(), error_code::kUnknown,
                      "Cannot read the values");
    }
  }

  void Store(const std::string& key, const std::string& value) {
    HashTablePtr attributes(g_hash_table_new(g_str_hash, g_str_equal));
    g_hash_table_insert(attributes.get(), const_cast<char*>(kAttributeStore),
                        const_cast<char*>(options_.store.c_str()));
    g_hash_table_insert(attributes.get(), const_cast<char*>(kAttributeKey),
                        const_cast<char*>(key.c_str()));
    ValuePtr secret(secret_value_new(value.data(),
                                     static_cast<gssize>(value.size()),
                                     "text/plain"));
    const std::string label = options_.store + ":" + key;
    GError* raw_error = nullptr;
    ObjectPtr<SecretItem> item(secret_item_create_sync(
        collection_.get(), Schema(), attributes.get(), label.c_str(),
        secret.get(), SECRET_ITEM_CREATE_REPLACE, nullptr, &raw_error));
    ErrorPtr error(raw_error);
    if (!item) {
      throw MapGError(error.get(), error_code::kUnknown,
                      "Cannot store the value of '" + key + "'");
    }
  }

  static void Delete(SecretItem* item, const std::string& key) {
    GError* raw_error = nullptr;
    const gboolean deleted = secret_item_delete_sync(item, nullptr, &raw_error);
    ErrorPtr error(raw_error);
    if (deleted) return;
    if (error && IsMissingObject(error.get())) return;
    if (!error) {
      throw Error(error_code::kAuthFailed,
                  "Deleting '" + key + "' was refused or cancelled.");
    }
    throw MapGError(error.get(), error_code::kUnknown,
                    "Cannot delete '" + key + "'");
  }

 private:
  const StoreOptions& options_;
  ObjectPtr<SecretService> service_;
  ObjectPtr<SecretCollection> collection_;
};

bool ExistsKey(const Request& request) {
  Session session(request.options);
  if (session.Collection(false) == nullptr) return false;
  return !session.Search(&request.key).empty();
}

std::optional<std::string> GetValue(const Request& request) {
  Session session(request.options);
  if (session.Collection(false) == nullptr) return std::nullopt;
  auto items = session.Search(&request.key);
  if (items.empty()) return std::nullopt;
  session.Unlock();
  SecretItem* item = items.front().get();
  session.LoadSecrets({item});
  std::optional<std::string> value = SecretOf(item);
  if (!value) {
    throw Error(error_code::kDeviceLocked,
                "The value of '" + request.key + "' is locked.");
  }
  if (!IsValidUtf8(*value)) {
    VaultError error = Error(error_code::kDataCorrupted,
                             "The value of '" + request.key +
                                 "' is not valid UTF-8.");
    error.unreadable_keys.push_back(request.key);
    throw error;
  }
  return value;
}

void SetValue(const Request& request) {
  Session session(request.options);
  session.Collection(true);
  session.Unlock();
  session.Store(request.key, request.value);
}

void DeleteValue(const Request& request) {
  Session session(request.options);
  if (session.Collection(false) == nullptr) return;
  auto items = session.Search(&request.key);
  if (items.empty()) return;
  session.Unlock();
  for (const auto& item : items) Session::Delete(item.get(), request.key);
}

// The items of the store whose key starts with the request's prefix.
std::vector<std::pair<std::string, ObjectPtr<SecretItem>>> Matching(
    Session& session, const Request& request) {
  std::vector<std::pair<std::string, ObjectPtr<SecretItem>>> matching;
  for (auto& item : session.Search(nullptr)) {
    std::string key = AttributeOf(item.get(), kAttributeKey);
    if (key.empty() || !HasPrefix(key, request.key_prefix)) continue;
    matching.emplace_back(std::move(key), std::move(item));
  }
  return matching;
}

std::map<std::string, std::string> ReadAll(const Request& request) {
  std::map<std::string, std::string> values;
  Session session(request.options);
  if (session.Collection(false) == nullptr) return values;
  auto matching = Matching(session, request);
  if (matching.empty()) return values;
  session.Unlock();
  std::vector<SecretItem*> items;
  for (const auto& entry : matching) items.push_back(entry.second.get());
  session.LoadSecrets(items);

  std::vector<std::string> locked;
  std::vector<std::string> unreadable;
  for (const auto& [key, item] : matching) {
    std::optional<std::string> value = SecretOf(item.get());
    if (!value) {
      locked.push_back(key);
    } else if (!IsValidUtf8(*value)) {
      unreadable.push_back(key);
    } else {
      values[key] = std::move(*value);
    }
  }
  if (!locked.empty()) {
    throw Error(error_code::kDeviceLocked,
                std::to_string(locked.size()) + " value(s) are locked.");
  }
  if (!unreadable.empty()) {
    VaultError error = Error(
        error_code::kDataCorrupted,
        std::to_string(unreadable.size()) + " value(s) are not valid UTF-8.");
    error.unreadable_keys = std::move(unreadable);
    throw error;
  }
  return values;
}

void DeleteAll(const Request& request) {
  Session session(request.options);
  if (session.Collection(false) == nullptr) return;
  auto matching = Matching(session, request);
  if (matching.empty()) return;
  session.Unlock();
  for (const auto& [key, item] : matching) Session::Delete(item.get(), key);
}

}  // namespace

VaultError MapGError(const GError* error, const char* fallback,
                     const std::string& what) {
  VaultError result = Error(fallback, what);
  if (error == nullptr) return result;
  result.message += ": ";
  result.message += error->message == nullptr ? "" : error->message;
  result.native_status = error->code;
  const gchar* domain = g_quark_to_string(error->domain);
  result.native_type = domain == nullptr ? "" : domain;
  if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
    result.code = error_code::kAuthFailed;
  } else if (g_error_matches(error, SECRET_ERROR, SECRET_ERROR_IS_LOCKED)) {
    result.code = error_code::kDeviceLocked;
  } else if (IsServiceUnavailable(error)) {
    result.code = error_code::kKeystoreUnavailable;
  }
  return result;
}

bool IsValidUtf8(const std::string& data) {
  size_t start = 0;
  while (start <= data.size()) {
    size_t end = data.find('\0', start);
    if (end == std::string::npos) end = data.size();
    if (end > start &&
        !g_utf8_validate_len(data.data() + start, end - start, nullptr)) {
      return false;
    }
    start = end + 1;
  }
  return true;
}

Response Execute(const Request& request) {
  Response response;
  try {
    switch (request.method) {
      case Method::kExistsKey:
        response.kind = Response::Kind::kBool;
        response.flag = ExistsKey(request);
        break;
      case Method::kGetValue: {
        std::optional<std::string> value = GetValue(request);
        if (value) {
          response.kind = Response::Kind::kBytes;
          response.bytes = std::move(*value);
        }
        break;
      }
      case Method::kSetValue:
        SetValue(request);
        break;
      case Method::kDeleteValue:
        DeleteValue(request);
        break;
      case Method::kReadAll:
        response.kind = Response::Kind::kMap;
        response.map = ReadAll(request);
        break;
      case Method::kDeleteAll:
        DeleteAll(request);
        break;
      case Method::kFssReadAll: {
        fss::ReadResult read = fss::Read(request.fss_application_id);
        response.kind = Response::Kind::kFss;
        response.map = std::move(read.values);
        response.failures = std::move(read.failures);
        break;
      }
      case Method::kFssDelete:
        fss::Delete(request.fss_application_id, request.fss_keys);
        break;
    }
  } catch (const VaultError& error) {
    response = Response();
    response.kind = Response::Kind::kError;
    response.error = error;
  } catch (const std::exception& exception) {
    response = Response();
    response.kind = Response::Kind::kError;
    response.error = Error(error_code::kUnknown, exception.what());
  }
  return response;
}

}  // namespace crossvault_linux
