#include "crossvault_windows_plugin.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <winrt/base.h>

#include <cwctype>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <thread>

#include "fss_windows.h"
#include "hello_windows.h"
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
constexpr char kArgRequireAuthentication[] = "requireAuthentication";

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

// requireAuthentication: true for biometricOrDeviceCredential. Windows Hello
// cannot insist on biometrics, so biometricOnly is unsupported for setValue;
// other calls ignore the argument.
bool ParseRequireAuthentication(const EncodableMap& args, bool writing) {
  const std::string level =
      OptionalString(args, kArgRequireAuthentication).value_or("none");
  if (level == "none") return false;
  if (level == "biometricOrDeviceCredential") return true;
  if (level == "biometricOnly") {
    if (!writing) return false;
    throw MakeError(error_code::kUnsupported,
                    "Windows Hello cannot require biometrics only; use "
                    "CrossvaultAuthentication.biometricOrDeviceCredential.");
  }
  throw MakeError(error_code::kInvalidArgument,
                  "Unknown requireAuthentication '" + level + "'.");
}

// Runs one storage call. `hello` unlocks protected values.
EncodableValue Dispatch(const std::string& method, const EncodableMap& args,
                        HelloProvider* hello) {
  StoreOptions options = ParseOptions(args);
  options.require_authentication =
      ParseRequireAuthentication(args, method == "setValue");
  options.hello = hello;
  if (method == "existsKey") {
    return EncodableValue(ExistsKey(options, RequiredString(args, kArgKey)));
  }
  if (method == "getValue") {
    std::optional<std::string> value =
        GetValue(options, RequiredString(args, kArgKey));
    if (value) return EncodableValue(std::move(*value));
    return EncodableValue();
  }
  if (method == "setValue") {
    SetValue(options, RequiredString(args, kArgKey),
             RequiredString(args, kArgValue));
    return EncodableValue();
  }
  if (method == "deleteValue") {
    DeleteValue(options, RequiredString(args, kArgKey));
    return EncodableValue();
  }
  if (method == "readAll") {
    EncodableMap map;
    for (auto& [key, value] :
         ReadAll(options, OptionalString(args, kArgKeyPrefix))) {
      map[EncodableValue(key)] = EncodableValue(std::move(value));
    }
    return EncodableValue(std::move(map));
  }
  // deleteAll
  DeleteAll(options, OptionalString(args, kArgKeyPrefix));
  return EncodableValue();
}

bool IsStorageMethod(const std::string& method) {
  return method == "existsKey" || method == "getValue" ||
         method == "setValue" || method == "deleteValue" ||
         method == "readAll" || method == "deleteAll";
}

constexpr UINT kAnswerMessage = WM_APP + 0x43;
constexpr wchar_t kWindowClass[] = L"CrossvaultWindowsPluginMessages";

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

CrossvaultWindowsPlugin::CrossvaultWindowsPlugin() {
  WNDCLASSEXW window_class{};
  window_class.cbSize = sizeof(window_class);
  window_class.lpfnWndProc = WindowProc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.lpszClassName = kWindowClass;
  RegisterClassExW(&window_class);  // fails harmlessly when registered
  window_ = CreateWindowExW(0, kWindowClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                            nullptr, GetModuleHandleW(nullptr), nullptr);
}

CrossvaultWindowsPlugin::~CrossvaultWindowsPlugin() {
  if (window_ != nullptr) DestroyWindow(window_);
}

// static
LRESULT CALLBACK CrossvaultWindowsPlugin::WindowProc(HWND window, UINT message,
                                                     WPARAM wparam,
                                                     LPARAM lparam) {
  if (message == kAnswerMessage) {
    std::unique_ptr<std::function<void()>> answer(
        reinterpret_cast<std::function<void()>*>(lparam));
    (*answer)();
    return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void CrossvaultWindowsPlugin::RunOnWorker(
    std::function<EncodableValue()> work, Result result) {
  if (window_ == nullptr) {
    result->Error(error_code::kKeystoreUnavailable,
                  "Windows Hello needs a message window, which could not be "
                  "created.");
    return;
  }
  const HWND window = window_;
  std::thread([work = std::move(work), result, window]() {
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
    std::function<void()> answer;
    try {
      EncodableValue value = work();
      answer = [result, value = std::move(value)]() { result->Success(value); };
    } catch (const VaultError& error) {
      VaultError reported = error;
      if (reported.code == error_code::kNeedsHello) {
        reported.code = error_code::kUnknown;
      }
      answer = [result, reported]() {
        result->Error(reported.code, reported.message, Details(reported));
      };
    }
    auto* posted = new std::function<void()>(std::move(answer));
    if (!PostMessageW(window, kAnswerMessage, 0,
                      reinterpret_cast<LPARAM>(posted))) {
      // The plugin is gone (engine shutdown): nobody can be answered.
      // Leaked on purpose: destroying an unanswered result off the platform
      // thread would touch the engine.
    }
    winrt::uninit_apartment();
  }).detach();
}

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
      return;
    }
    if (method == kFssDelete) {
      fss::Delete(ParseFssSource(*args), ParseFssKeys(*args));
      result->Success();
      return;
    }
    if (method == "authenticationAvailability") {
      ParseOptions(*args);
      RunOnWorker([]() { return EncodableValue(HelloAvailability()); },
                  Result(std::move(result)));
      return;
    }
    if (!IsStorageMethod(method)) {
      result->NotImplemented();
      return;
    }
    DeferredHelloProvider deferred;
    try {
      result->Success(Dispatch(method, *args, &deferred));
    } catch (const VaultError& error) {
      if (error.code != error_code::kNeedsHello) throw;
      // A protected value: again on a worker, which can wait for the
      // prompt. The call is repeated from the start; it changed nothing
      // that the repeat does not redo.
      RunOnWorker(
          [method, args = *args]() {
            WindowsHelloProvider hello;
            return Dispatch(method, args, &hello);
          },
          Result(std::move(result)));
    }
  } catch (const VaultError& error) {
    result->Error(error.code, error.message, Details(error));
  }
}

}  // namespace crossvault_windows
