#include "include/crossvault_linux/crossvault_linux_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>

#include <exception>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "crossvault_linux_plugin_private.h"
#include "serial_worker.h"
#include "vault.h"

#define CROSSVAULT_LINUX_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), crossvault_linux_plugin_get_type(), \
                              CrossvaultLinuxPlugin))

struct _CrossvaultLinuxPlugin {
  GObject parent_instance;
};

G_DEFINE_TYPE(CrossvaultLinuxPlugin, crossvault_linux_plugin,
              g_object_get_type())

namespace crossvault_linux {

namespace {

// CrossvaultChannel argument keys.
constexpr char kArgKey[] = "key";
constexpr char kArgValue[] = "value";
constexpr char kArgKeyPrefix[] = "keyPrefix";
constexpr char kArgNamespace[] = "namespace";
constexpr char kArgCollection[] = "collection";

// FlutterSecureStorageChannel method and argument names.
constexpr char kFssReadAll[] = "fssReadAll";
constexpr char kFssDelete[] = "fssDelete";
constexpr char kArgFssApplicationId[] = "fssLinuxApplicationId";
constexpr char kArgFssKeys[] = "fssKeys";

VaultError InvalidArgument(std::string message) {
  VaultError error;
  error.code = error_code::kInvalidArgument;
  error.message = std::move(message);
  return error;
}

FlValue* Find(FlValue* args, const char* name) {
  FlValue* value = fl_value_lookup_string(args, name);
  if (value == nullptr || fl_value_get_type(value) == FL_VALUE_TYPE_NULL) {
    return nullptr;
  }
  return value;
}

std::optional<std::string> OptionalString(FlValue* args, const char* name) {
  FlValue* value = Find(args, name);
  if (value == nullptr) return std::nullopt;
  if (fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    throw InvalidArgument(std::string("Argument '") + name +
                          "' must be a string.");
  }
  return std::string(fl_value_get_string(value));
}

std::string RequiredString(FlValue* args, const char* name) {
  std::optional<std::string> value = OptionalString(args, name);
  if (!value || value->empty()) {
    throw InvalidArgument(std::string("Argument '") + name +
                          "' is required.");
  }
  return *value;
}

// A value: UTF-8 bytes (Uint8List, what the Dart side sends) or a string.
std::string RequiredBytes(FlValue* args, const char* name) {
  FlValue* value = Find(args, name);
  if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_UINT8_LIST) {
    const uint8_t* data = fl_value_get_uint8_list(value);
    return std::string(reinterpret_cast<const char*>(data),
                       fl_value_get_length(value));
  }
  if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
    return std::string(fl_value_get_string(value));
  }
  throw InvalidArgument(std::string("Argument '") + name +
                        "' must be a Uint8List.");
}

StoreOptions ParseOptions(FlValue* args) {
  StoreOptions options;
  std::optional<std::string> store = OptionalString(args, kArgNamespace);
  options.store = store ? *store : DefaultStore();
  if (options.store.empty()) {
    throw InvalidArgument("LinuxOptions.prefix must not be empty.");
  }
  options.collection =
      OptionalString(args, kArgCollection).value_or(kDefaultCollection);
  if (options.collection.empty()) {
    throw InvalidArgument("LinuxOptions.collection must not be empty.");
  }
  return options;
}

// flutter_secure_storage's application ID: the argument, else the ID of the
// default GApplication (the Flutter runner sets it from APPLICATION_ID).
std::string FssApplicationId(FlValue* args) {
  if (auto id = OptionalString(args, kArgFssApplicationId)) {
    if (id->empty()) {
      throw InvalidArgument("linuxApplicationId must not be empty.");
    }
    return *id;
  }
  GApplication* application = g_application_get_default();
  const gchar* id = application == nullptr
                        ? nullptr
                        : g_application_get_application_id(application);
  if (id == nullptr || id[0] == '\0') {
    throw InvalidArgument(
        "The application has no ID: pass "
        "FlutterSecureStorageSource.linuxApplicationId.");
  }
  return id;
}

std::vector<std::string> FssKeys(FlValue* args) {
  FlValue* list = Find(args, kArgFssKeys);
  if (list == nullptr || fl_value_get_type(list) != FL_VALUE_TYPE_LIST) {
    throw InvalidArgument("Argument 'fssKeys' must be a list of strings.");
  }
  std::vector<std::string> keys;
  for (size_t i = 0; i < fl_value_get_length(list); ++i) {
    FlValue* key = fl_value_get_list_value(list, i);
    if (fl_value_get_type(key) != FL_VALUE_TYPE_STRING) {
      throw InvalidArgument("Argument 'fssKeys' must be a list of strings.");
    }
    keys.emplace_back(fl_value_get_string(key));
  }
  return keys;
}

FlValue* Bytes(const std::string& data) {
  return fl_value_new_uint8_list(reinterpret_cast<const uint8_t*>(data.data()),
                                 data.size());
}

FlValue* Details(const VaultError& error) {
  if (!error.native_status && error.native_type.empty() &&
      error.unreadable_keys.empty()) {
    return nullptr;
  }
  FlValue* details = fl_value_new_map();
  if (error.native_status) {
    fl_value_set_string_take(details, "nativeStatus",
                             fl_value_new_int(*error.native_status));
  }
  if (!error.native_type.empty()) {
    fl_value_set_string_take(details, "nativeType",
                             fl_value_new_string(error.native_type.c_str()));
  }
  if (!error.unreadable_keys.empty()) {
    FlValue* keys = fl_value_new_list();
    for (const auto& key : error.unreadable_keys) {
      fl_value_append_take(keys, fl_value_new_string(key.c_str()));
    }
    fl_value_set_string_take(details, "unreadableKeys", keys);
  }
  return details;
}

// A call waiting for the worker, and then for the platform thread. Without a
// request, `response` is already set (bad arguments).
struct PendingCall {
  FlMethodCall* method_call;
  GMainContext* context;
  std::optional<Request> request;
  Response response;
};

gboolean RespondOnPlatformThread(gpointer data) {
  auto* pending = static_cast<PendingCall*>(data);
  g_autoptr(FlMethodResponse) response = ToMethodResponse(pending->response);
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(pending->method_call, response, &error)) {
    g_warning("crossvault: failed to send a response: %s", error->message);
  }
  return G_SOURCE_REMOVE;
}

void FreePendingCall(gpointer data) {
  auto* pending = static_cast<PendingCall*>(data);
  g_object_unref(pending->method_call);
  g_main_context_unref(pending->context);
  delete pending;
}

void HandleMethodCall(FlMethodCall* method_call) {
  std::optional<Request> request;
  Response response;
  try {
    request = ParseRequest(fl_method_call_get_name(method_call),
                           fl_method_call_get_args(method_call));
    if (!request) {
      g_autoptr(FlMethodResponse) not_implemented =
          FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
      fl_method_call_respond(method_call, not_implemented, nullptr);
      return;
    }
  } catch (const VaultError& error) {
    response.kind = Response::Kind::kError;
    response.error = error;
  }

  // The worker runs the request; the response goes back through an idle
  // source on this (the platform) thread's main context, because FlValue and
  // the engine are not thread-safe. An argument error takes the same path,
  // so responses keep the order of the calls.
  auto* pending = new PendingCall{FL_METHOD_CALL(g_object_ref(method_call)),
                                  g_main_context_ref_thread_default(),
                                  std::move(request), std::move(response)};
  SerialWorker::Shared().Post([pending] {
    if (pending->request) pending->response = Execute(*pending->request);
    GSource* source = g_idle_source_new();
    g_source_set_priority(source, G_PRIORITY_DEFAULT);
    g_source_set_callback(source, RespondOnPlatformThread, pending,
                          FreePendingCall);
    g_source_attach(source, pending->context);
    g_source_unref(source);
  });
}

}  // namespace

std::string DefaultStore() {
  GApplication* application = g_application_get_default();
  const gchar* id = application == nullptr
                        ? nullptr
                        : g_application_get_application_id(application);
  if (id != nullptr && id[0] != '\0') return id;
  const gchar* program = g_get_prgname();
  if (program != nullptr && program[0] != '\0') return program;
  return "crossvault";
}

std::optional<Request> ParseRequest(const std::string& method, FlValue* args) {
  Request request;
  if (method == "existsKey") {
    request.method = Method::kExistsKey;
  } else if (method == "getValue") {
    request.method = Method::kGetValue;
  } else if (method == "setValue") {
    request.method = Method::kSetValue;
  } else if (method == "deleteValue") {
    request.method = Method::kDeleteValue;
  } else if (method == "readAll") {
    request.method = Method::kReadAll;
  } else if (method == "deleteAll") {
    request.method = Method::kDeleteAll;
  } else if (method == kFssReadAll) {
    request.method = Method::kFssReadAll;
  } else if (method == kFssDelete) {
    request.method = Method::kFssDelete;
  } else {
    return std::nullopt;
  }
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    throw InvalidArgument("Arguments must be a map.");
  }
  if (request.method == Method::kFssReadAll ||
      request.method == Method::kFssDelete) {
    request.fss_application_id = FssApplicationId(args);
    if (request.method == Method::kFssDelete) request.fss_keys = FssKeys(args);
    return request;
  }
  request.options = ParseOptions(args);
  switch (request.method) {
    case Method::kReadAll:
    case Method::kDeleteAll:
      request.key_prefix = OptionalString(args, kArgKeyPrefix);
      break;
    case Method::kSetValue:
      request.key = RequiredString(args, kArgKey);
      request.value = RequiredBytes(args, kArgValue);
      if (!IsValidUtf8(request.value)) {
        throw InvalidArgument("Argument 'value' must be UTF-8.");
      }
      break;
    default:
      request.key = RequiredString(args, kArgKey);
      break;
  }
  return request;
}

FlMethodResponse* ToMethodResponse(const Response& response) {
  g_autoptr(FlValue) result = nullptr;
  switch (response.kind) {
    case Response::Kind::kError: {
      g_autoptr(FlValue) details = Details(response.error);
      return FL_METHOD_RESPONSE(fl_method_error_response_new(
          response.error.code.c_str(), response.error.message.c_str(),
          details));
    }
    case Response::Kind::kNull:
      break;
    case Response::Kind::kBool:
      result = fl_value_new_bool(response.flag);
      break;
    case Response::Kind::kBytes:
      result = Bytes(response.bytes);
      break;
    case Response::Kind::kFss: {
      result = fl_value_new_map();
      FlValue* values = fl_value_new_map();
      for (const auto& [key, value] : response.map) {
        fl_value_set_take(values,
                          fl_value_new_string_sized(key.data(), key.size()),
                          Bytes(value));
      }
      FlValue* failures = fl_value_new_map();
      for (const auto& [key, error] : response.failures) {
        FlValue* failure = fl_value_new_map();
        fl_value_set_string_take(failure, "code",
                                 fl_value_new_string(error.code.c_str()));
        fl_value_set_string_take(failure, "message",
                                 fl_value_new_string(error.message.c_str()));
        fl_value_set_take(failures,
                          fl_value_new_string_sized(key.data(), key.size()),
                          failure);
      }
      fl_value_set_string_take(result, "values", values);
      fl_value_set_string_take(result, "failures", failures);
      break;
    }
    case Response::Kind::kMap:
      result = fl_value_new_map();
      for (const auto& [key, value] : response.map) {
        fl_value_set_take(result,
                          fl_value_new_string_sized(key.data(), key.size()),
                          Bytes(value));
      }
      break;
  }
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

}  // namespace crossvault_linux

static void crossvault_linux_plugin_dispose(GObject* object) {
  G_OBJECT_CLASS(crossvault_linux_plugin_parent_class)->dispose(object);
}

static void crossvault_linux_plugin_class_init(
    CrossvaultLinuxPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = crossvault_linux_plugin_dispose;
}

static void crossvault_linux_plugin_init(CrossvaultLinuxPlugin* self) {}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* method_call,
                           gpointer user_data) {
  crossvault_linux::HandleMethodCall(method_call);
}

void crossvault_linux_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  CrossvaultLinuxPlugin* plugin = CROSSVAULT_LINUX_PLUGIN(
      g_object_new(crossvault_linux_plugin_get_type(), nullptr));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel =
      fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                            "crossvault", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_cb,
                                            g_object_ref(plugin),
                                            g_object_unref);

  g_object_unref(plugin);
}
