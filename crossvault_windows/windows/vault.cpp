// The six contract operations over the DPAPI file store, with migration from
// the 1.x Credential Manager items, and the Credential Manager backend.

#include "vault.h"

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "vault_internal.h"

namespace crossvault_windows {

using internal::CredentialItem;
using internal::CredentialLock;
using internal::CredentialStore;
using internal::Envelope;
using internal::FileStore;
using internal::MakeError;
using internal::StoreLock;
using internal::TpmKey;

namespace {

bool StartsWith(const std::string& text, const std::optional<std::string>& prefix) {
  return !prefix || text.compare(0, prefix->size(), *prefix) == 0;
}

bool IsValidNamespace(const std::string& name) {
  if (name.empty() || name.size() > 200) return false;
  for (char c : name) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
    if (!ok) return false;
  }
  return name != "." && name != "..";
}

// A file store opened for one operation.
struct FileContext {
  explicit FileContext(const StoreOptions& o)
      : options(o),
        directory(StoreDirectory(o)),
        lock(directory),
        files(directory, StoreEntropy(o)),
        credentials(o.name_space) {}
  FileContext(const FileContext&) = delete;
  FileContext& operator=(const FileContext&) = delete;

  // Seals a value for this store: TPM-wrapped when use_tpm, then sealed
  // with the Windows Hello key when `protect`.
  Envelope Seal(const std::string& key, const std::string& value,
                bool protect) {
    Envelope envelope;
    envelope.key = key;
    if (options.use_tpm) {
      envelope.tpm_wrapped = true;
      envelope.payload = Tpm(true).Wrap(key, value);
    } else {
      envelope.payload = value;
    }
    if (protect) {
      envelope.hello_wrapped = true;
      envelope.payload = internal::HelloWrap(Hello(true), key, envelope.payload);
    }
    return envelope;
  }

  // Opens a stored envelope, whatever use_tpm and require_authentication
  // say now.
  std::string Open(const Envelope& envelope) {
    if (!envelope.hello_wrapped) return OpenInner(envelope, envelope.payload);
    // A truncated payload fails before the prompt.
    internal::HelloKeyIdOf(envelope.payload);
    std::string inner =
        internal::HelloUnwrap(Hello(false), envelope.key, envelope.payload);
    internal::ScopedWipe wipe_inner(inner);
    return OpenInner(envelope, inner);
  }

  std::string OpenInner(const Envelope& envelope, const std::string& inner) {
    if (!envelope.tpm_wrapped) return inner;
    return Tpm(false).Unwrap(envelope.key, inner);
  }

  // The store's Windows Hello secret: one prompt per operation. A failure
  // is kept, so a readAll never prompts twice.
  const HelloSecret& Hello(bool create) {
    if (hello_secret) return *hello_secret;
    if (hello_error) throw *hello_error;
    if (options.hello == nullptr) {
      throw MakeError(error_code::kKeystoreUnavailable,
                      "Windows Hello is not available to this call.");
    }
    try {
      hello_secret = options.hello->Unlock(HelloKeyName(options),
                                           HelloChallenge(options), create);
    } catch (const VaultError& error) {
      hello_error = error;
      throw;
    }
    return *hello_secret;
  }

  TpmKey& Tpm(bool create) {
    if (!tpm || (create && !tpm_created)) {
      tpm = TpmKey::Open(TpmKeyName(options), create);
      tpm_created = create;
    }
    return *tpm;
  }

  // Copies a 1.x value into the file store, reads it back, then deletes the
  // credential. The credential stays when anything before the delete fails.
  void Migrate(const std::string& key, const std::string& value) {
    files.Write(Seal(key, value, /*protect=*/false));
    std::optional<Envelope> stored = files.Read(key);
    if (!stored || Open(*stored) != value) {
      files.Remove(key);
      throw MakeError(error_code::kDataCorrupted,
                      "Migrated value did not read back; the Credential "
                      "Manager item was kept.");
    }
    try {
      credentials.Remove(key);
    } catch (const VaultError&) {
      // The file store holds the value now and shadows the credential;
      // deleteValue and deleteAll remove it later.
    }
  }

  bool migrate() const { return options.migrate_from_credential_manager; }

  const StoreOptions& options;
  std::wstring directory;
  StoreLock lock;
  FileStore files;
  CredentialStore credentials;
  std::unique_ptr<TpmKey> tpm;
  bool tpm_created = false;
  std::optional<HelloSecret> hello_secret;
  std::optional<VaultError> hello_error;
};

[[noreturn]] void ThrowUnreadable(std::vector<std::string> keys,
                                  std::vector<std::wstring> files,
                                  bool all_invalidated,
                                  const VaultError& first) {
  VaultError error;
  error.code = all_invalidated ? error_code::kKeyInvalidated
                               : error_code::kDataCorrupted;
  error.message = std::to_string(keys.size() + files.size()) +
                  " item(s) cannot be read";
  if (!files.empty()) {
    error.message += "; " + std::to_string(files.size()) +
                     " item file(s) cannot be decrypted, so their keys are "
                     "unknown (deleteAll() without a prefix removes them)";
  }
  error.message += ". First error: " + first.message;
  error.native_status = first.native_status;
  error.native_type = first.native_type;
  error.unreadable_keys = std::move(keys);
  throw error;
}

// Errors that say nothing about the stored data: they fail the whole call.
bool IsTransient(const VaultError& error) {
  return error.code == error_code::kKeystoreUnavailable ||
         error.code == error_code::kUnknown ||
         error.code == error_code::kAuthFailed ||
         error.code == error_code::kNeedsHello;
}

}  // namespace

void ValidateKey(const std::string& key) {
  if (key.empty()) {
    throw MakeError(error_code::kInvalidArgument, "Key must not be empty.");
  }
  for (char c : key) {
    const unsigned char byte = static_cast<unsigned char>(c);
    if (byte < 0x20 || byte == 0x7F) {
      throw MakeError(error_code::kInvalidArgument,
                      "Key must not contain control characters.");
    }
  }
  internal::Utf8ToWide(key);
}

void ValidateOptions(const StoreOptions& options) {
  if (!IsValidNamespace(options.name_space)) {
    throw MakeError(error_code::kInvalidArgument,
                    "Namespace must be non-empty and use only letters, "
                    "digits, '.', '_' and '-'.");
  }
  if (options.persist != CRED_PERSIST_SESSION &&
      options.persist != CRED_PERSIST_LOCAL_MACHINE) {
    throw MakeError(error_code::kInvalidArgument,
                    "Only WindowsPersist.session and localMachine are "
                    "supported.");
  }
  if (options.backend == Backend::kCredentialManager && options.use_tpm) {
    throw MakeError(error_code::kUnsupported,
                    "useTPM needs WindowsStorageBackend.dpapiFile.");
  }
  if (options.backend == Backend::kCredentialManager &&
      options.require_authentication) {
    throw MakeError(error_code::kInvalidArgument,
                    "requireAuthentication needs WindowsStorageBackend.dpapiFile.");
  }
}

bool ExistsKey(const StoreOptions& options, const std::string& key) {
  ValidateOptions(options);
  ValidateKey(key);
  if (options.backend == Backend::kCredentialManager) {
    CredentialLock lock(options.name_space);
    return CredentialStore(options.name_space).Exists(key);
  }
  FileContext store(options);
  if (store.files.Exists(key)) return true;
  return store.migrate() && store.credentials.Exists(key);
}

std::optional<std::string> GetValue(const StoreOptions& options,
                                    const std::string& key) {
  ValidateOptions(options);
  ValidateKey(key);
  if (options.backend == Backend::kCredentialManager) {
    CredentialLock lock(options.name_space);
    return CredentialStore(options.name_space).Read(key);
  }
  FileContext store(options);
  if (std::optional<Envelope> envelope = store.files.Read(key)) {
    return store.Open(*envelope);
  }
  if (!store.migrate()) return std::nullopt;
  std::optional<std::string> legacy = store.credentials.Read(key);
  if (legacy) store.Migrate(key, *legacy);
  return legacy;
}

void SetValue(const StoreOptions& options, const std::string& key,
              const std::string& value) {
  ValidateOptions(options);
  ValidateKey(key);
  internal::Utf8ToWide(value);
  if (options.backend == Backend::kCredentialManager) {
    CredentialLock lock(options.name_space);
    CredentialStore(options.name_space).Write(key, value, options.persist);
    return;
  }
  if (value.size() > kMaxValueBytes) {
    throw MakeError(error_code::kValueTooLarge,
                    "The value is larger than " +
                        std::to_string(kMaxValueBytes) + " bytes.");
  }
  FileContext store(options);
  store.files.Write(store.Seal(key, value, options.require_authentication));
  if (store.migrate()) {
    try {
      // A 1.x copy of this key is stale now; do not leave the old secret.
      store.credentials.Remove(key);
    } catch (const VaultError&) {
      // Shadowed by the file; deleteValue retries.
    }
  }
}

void DeleteValue(const StoreOptions& options, const std::string& key) {
  ValidateOptions(options);
  ValidateKey(key);
  if (options.backend == Backend::kCredentialManager) {
    CredentialLock lock(options.name_space);
    CredentialStore(options.name_space).Remove(key);
    return;
  }
  FileContext store(options);
  store.files.Remove(key);
  if (store.migrate()) store.credentials.Remove(key);
}

std::map<std::string, std::string> ReadAll(
    const StoreOptions& options, const std::optional<std::string>& prefix) {
  ValidateOptions(options);
  std::map<std::string, std::string> result;
  std::vector<std::string> unreadable;
  std::vector<std::wstring> unreadable_files;
  std::optional<VaultError> first_error;
  bool all_invalidated = true;
  auto fail = [&](const VaultError& error) {
    if (IsTransient(error)) throw error;  // nothing is lost; retry later
    if (!first_error) first_error = error;
    if (error.code != error_code::kKeyInvalidated) all_invalidated = false;
  };

  if (options.backend == Backend::kCredentialManager) {
    CredentialLock lock(options.name_space);
    for (CredentialItem& item :
         CredentialStore(options.name_space).List(/*decode=*/true)) {
      if (!StartsWith(item.key, prefix)) continue;
      if (item.value) {
        result.emplace(item.key, std::move(*item.value));
      } else {
        fail(*item.error);
        unreadable.push_back(item.key);
      }
    }
  } else {
    FileContext store(options);
    if (store.migrate()) {
      for (CredentialItem& item : store.credentials.List(/*decode=*/true)) {
        if (!StartsWith(item.key, prefix) || store.files.Exists(item.key)) {
          continue;
        }
        if (!item.value) {
          fail(*item.error);
          unreadable.push_back(item.key);
          continue;
        }
        store.Migrate(item.key, *item.value);
      }
    }
    for (FileStore::Item& item : store.files.List()) {
      if (!item.envelope) {
        // The key is inside the encrypted envelope, so it is unknown and
        // may or may not match the prefix. Report it either way.
        fail(*item.error);
        unreadable_files.push_back(item.file_name);
        continue;
      }
      if (!StartsWith(item.envelope->key, prefix)) continue;
      try {
        result[item.envelope->key] = store.Open(*item.envelope);
      } catch (const VaultError& error) {
        fail(error);
        unreadable.push_back(item.envelope->key);
      }
    }
  }
  if (first_error) {
    ThrowUnreadable(std::move(unreadable), std::move(unreadable_files),
                    all_invalidated, *first_error);
  }
  return result;
}

void DeleteAll(const StoreOptions& options,
               const std::optional<std::string>& prefix) {
  ValidateOptions(options);
  if (options.backend == Backend::kCredentialManager) {
    CredentialLock lock(options.name_space);
    CredentialStore credentials(options.name_space);
    for (const CredentialItem& item : credentials.List(/*decode=*/false)) {
      if (StartsWith(item.key, prefix)) credentials.RemoveTarget(item.target);
    }
    return;
  }
  FileContext store(options);
  if (store.migrate()) {
    for (const CredentialItem& item : store.credentials.List(/*decode=*/false)) {
      if (StartsWith(item.key, prefix)) {
        store.credentials.Remove(item.key);
      }
    }
  }
  for (const FileStore::Item& item : store.files.List()) {
    if (!prefix) {
      store.files.RemoveFile(item.file_name);
    } else if (item.envelope && StartsWith(item.envelope->key, prefix)) {
      store.files.RemoveFile(item.file_name);
    }
    // With a prefix, a file that cannot be decrypted is kept: its key is
    // unknown, so it may belong to another prefix.
  }
  if (!prefix) store.files.RemoveTemporaryFiles();
}

}  // namespace crossvault_windows
