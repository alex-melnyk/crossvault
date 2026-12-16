#include "crossvault_windows_plugin.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <cwctype>
#include <memory>
#include <optional>
#include <string>

#include "fss_windows.h"
#include "vault.h"
#include "vault_internal.h"

namespace crossvault_windows {

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using internal::MakeError;

// CrossvaultChannel argument keys.
constexpr char kArgKey[] = "key";
constexpr char kArgValue[] = "value";
constexpr char kArgKeyPrefix[] = "keyPrefix";
constexpr char kArgNamespace[] = "namespace";
constexpr char kArgBackend[] = "backend";
constexpr char kArgMigrate[] = "migrateFromCredentialManager";
constexpr char kArgStorageDirectory[] = "storageDirectory";
constexpr char kArgPersist[] = "persist";
constexpr char kArgUseTpm[] = "useTPM";

// FlutterSecureStorageChannel method and argument names.
constexpr char kFssReadAll[] = "fssReadAll";
constexpr char kFssDelete[] = "fssDelete";
constexpr char kArgFssDirectory[] = "fssWindowsDirectory";
constexpr char kArgFssLegacyPrefix[] = "fssWindowsLegacyPrefix";
constexpr char kArgFssKeys[] = "fssKeys";

const EncodableValue* Find(const EncodableMap& args, const char* name) {
  auto it = args.find(EncodableValue(name));
  if (it == args.end() || it->second.IsNull()) return nullptr;
  return &it->second;
}

std::optional<std::string> OptionalString(const EncodableMap& args,
                                          const char* name) {
  const EncodableValue* value = Find(args, name);
  if (value == nullptr) return std::nullopt;
  const auto* text = std::get_if<std::string>(value);
  if (text == nullptr) {
    throw MakeError(error_code::kInvalidArgument,
                    std::string("Argument '") + name + "' must be a string.");
  }
  return *text;
}

std::string RequiredString(const EncodableMap& args, const char* name) {
  std::optional<std::string> value = OptionalString(args, name);
  if (!value) {
    throw MakeError(error_code::kInvalidArgument,
                    std::string("Argument '") + name + "' is required.");
  }
  return *value;
}

bool OptionalBool(const EncodableMap& args, const char* name, bool fallback) {
  const EncodableValue* value = Find(args, name);
  if (value == nullptr) return fallback;
  const auto* flag = std::get_if<bool>(value);
  if (flag == nullptr) {
    throw MakeError(error_code::kInvalidArgument,
                    std::string("Argument '") + name + "' must be a bool.");
  }
  return *flag;
}

bool IsAbsolute(const std::wstring& path) {
  if (path.size() >= 3 && iswalpha(path[0]) && path[1] == L':' &&
      (path[2] == L'\\' || path[2] == L'/')) {
    return true;
  }
  return path.size() >= 2 && path[0] == L'\\' && path[1] == L'\\';
}

StoreOptions ParseOptions(const EncodableMap& args) {
  StoreOptions options;
  if (auto name = OptionalString(args, kArgNamespace)) options.name_space = *name;

  const std::string backend =
      OptionalString(args, kArgBackend).value_or("dpapiFile");
  if (backend == "dpapiFile") {
    options.backend = Backend::kDpapiFile;
  } else if (backend == "credentialManager") {
    options.backend = Backend::kCredentialManager;
  } else {
    throw MakeError(error_code::kInvalidArgument,
                    "Unknown backend '" + backend + "'.");
  }

  options.migrate_from_credential_manager = OptionalBool(args, kArgMigrate, true);
  options.use_tpm = OptionalBool(args, kArgUseTpm, false);

  const std::string persist =
      OptionalString(args, kArgPersist).value_or("localMachine");
  if (persist == "localMachine") {
    options.persist = CRED_PERSIST_LOCAL_MACHINE;
  } else if (persist == "session") {
    options.persist = CRED_PERSIST_SESSION;
  } else if (persist == "enterprise") {
    throw MakeError(error_code::kInvalidArgument,
                    "WindowsPersist.enterprise roams secrets off the device "
                    "and is not supported.");
  } else {
    throw MakeError(error_code::kInvalidArgument,
                    "Unknown persist '" + persist + "'.");
  }

  if (auto directory = OptionalString(args, kArgStorageDirectory)) {
    const std::wstring wide = internal::Utf8ToWide(*directory);
    if (!IsAbsolute(wide)) {
      throw MakeError(error_code::kInvalidArgument,
                      "storageDirectory must be an absolute path.");
    }
    const DWORD size = GetFullPathNameW(wide.c_str(), 0, nullptr, nullptr);
    std::wstring full(size, L'\0');
    const DWORD length =
        size == 0 ? 0 : GetFullPathNameW(wide.c_str(), size, full.data(), nullptr);
    if (length == 0 || length >= size) {
      throw internal::Win32Error(error_code::kInvalidArgument,
                                 "Invalid storageDirectory", GetLastError());
    }
    full.resize(length);
    options.storage_directory = full;
  }
  return options;
}

fss::Source ParseFssSource(const EncodableMap& args) {
  std::optional<std::wstring> directory;
  if (auto text = OptionalString(args, kArgFssDirectory)) {
    directory = internal::Utf8ToWide(*text);
    if (!IsAbsolute(*directory)) {
      throw MakeError(error_code::kInvalidArgument,
                      "FlutterSecureStorageSource.windowsDirectory must be an "
                      "absolute path.");
    }
  }
  return fss::MakeSource(directory, OptionalString(args, kArgFssLegacyPrefix));
}

std::vector<std::string> ParseFssKeys(const EncodableMap& args) {
  const EncodableValue* value = Find(args, kArgFssKeys);
  const auto* list = value == nullptr ? nullptr : std::get_if<EncodableList>(value);
  if (list == nullptr) {
    throw MakeError(error_code::kInvalidArgument,
                    "Argument 'fssKeys' must be a list of strings.");
  }
  std::vector<std::string> keys;
  for (const auto& item : *list) {
    const auto* key = std::get_if<std::string>(&item);
    if (key == nullptr) {
      throw MakeError(error_code::kInvalidArgument,
                      "Argument 'fssKeys' must be a list of strings.");
    }
    keys.push_back(*key);
  }
  return keys;
}

EncodableValue FssReadAll(const EncodableMap& args) {
  const fss::ReadResult read = fss::Read(ParseFssSource(args));
  EncodableMap values;
  for (const auto& [key, value] : read.values) {
    values[EncodableValue(key)] = EncodableValue(value);
  }
  EncodableMap failures;
  for (const auto& [key, error] : read.failures) {
    failures[EncodableValue(key)] = EncodableValue(EncodableMap{
        {EncodableValue("code"), EncodableValue(error.code)},
        {EncodableValue("message"), EncodableValue(error.message)},
    });
  }
  return EncodableValue(EncodableMap{
      {EncodableValue("values"), EncodableValue(std::move(values))},
      {EncodableValue("failures"), EncodableValue(std::move(failures))},
  });
}

EncodableValue Details(const VaultError& error) {
  EncodableMap details;
  if (error.native_status) {
    details[EncodableValue("nativeStatus")] =
        EncodableValue(static_cast<int64_t>(*error.native_status));
  }
  if (!error.native_type.empty()) {
    details[EncodableValue("nativeType")] = EncodableValue(error.native_type);
  }
  if (!error.unreadable_keys.empty()) {
    EncodableList keys;
    for (const auto& key : error.unreadable_keys) keys.emplace_back(key);
    details[EncodableValue("unreadableKeys")] = EncodableValue(keys);
  }
  if (details.empty()) return EncodableValue();
  return EncodableValue(details);
}

}  // namespace

// static
void CrossvaultWindowsPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      registrar->messenger(), "crossvault",
      &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<CrossvaultWindowsPlugin>();

  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto& call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}

CrossvaultWindowsPlugin::CrossvaultWindowsPlugin() {}

CrossvaultWindowsPlugin::~CrossvaultWindowsPlugin() {}

void CrossvaultWindowsPlugin::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = method_call.method_name();
  try {
    const auto* args = std::get_if<EncodableMap>(method_call.arguments());
    if (args == nullptr) {
      throw MakeError(error_code::kInvalidArgument, "Arguments must be a map.");
    }
    if (method == kFssReadAll) {
      result->Success(FssReadAll(*args));
    } else if (method == kFssDelete) {
      fss::Delete(ParseFssSource(*args), ParseFssKeys(*args));
      result->Success();
    } else if (method == "existsKey") {
      const StoreOptions options = ParseOptions(*args);
      result->Success(
          EncodableValue(ExistsKey(options, RequiredString(*args, kArgKey))));
    } else if (method == "getValue") {
      const StoreOptions options = ParseOptions(*args);
      std::optional<std::string> value =
          GetValue(options, RequiredString(*args, kArgKey));
      if (value) {
        result->Success(EncodableValue(std::move(*value)));
      } else {
        result->Success();
      }
    } else if (method == "setValue") {
      const StoreOptions options = ParseOptions(*args);
      SetValue(options, RequiredString(*args, kArgKey),
               RequiredString(*args, kArgValue));
      result->Success();
    } else if (method == "deleteValue") {
      const StoreOptions options = ParseOptions(*args);
      DeleteValue(options, RequiredString(*args, kArgKey));
      result->Success();
    } else if (method == "readAll") {
      const StoreOptions options = ParseOptions(*args);
      EncodableMap map;
      for (auto& [key, value] :
           ReadAll(options, OptionalString(*args, kArgKeyPrefix))) {
        map[EncodableValue(key)] = EncodableValue(std::move(value));
      }
      result->Success(EncodableValue(std::move(map)));
    } else if (method == "deleteAll") {
      const StoreOptions options = ParseOptions(*args);
      DeleteAll(options, OptionalString(*args, kArgKeyPrefix));
      result->Success();
    } else {
      result->NotImplemented();
    }
  } catch (const VaultError& error) {
    result->Error(error.code, error.message, Details(error));
  }
}

}  // namespace crossvault_windows
