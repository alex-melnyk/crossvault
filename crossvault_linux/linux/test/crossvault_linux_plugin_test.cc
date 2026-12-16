// Unit tests for the Linux storage layer and the method-channel glue.
//
// Build them with the example app (it sets include_crossvault_linux_tests)
// and run build/linux/x64/debug/plugins/crossvault_linux/crossvault_linux_test.
//
// Tests that need a running, unlocked Secret Service run only with
// CROSSVAULT_TEST_SECRET_SERVICE=1. Tests that expect no Secret Service run
// only with CROSSVAULT_TEST_NO_SECRET_SERVICE=1. Both use their own store
// and remove everything they create.

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>
#include <libsecret/secret.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "crossvault_linux_plugin_private.h"
#include "serial_worker.h"
#include "vault.h"

namespace crossvault_linux {
namespace test {

namespace {

using ::testing::ElementsAre;
using ::testing::HasSubstr;

bool Enabled(const char* name) {
  const gchar* value = g_getenv(name);
  return value != nullptr && strcmp(value, "1") == 0;
}

FlValue* Map(std::initializer_list<std::pair<const char*, FlValue*>> entries) {
  FlValue* map = fl_value_new_map();
  for (const auto& [name, value] : entries) {
    fl_value_set_string_take(map, name,
                             value == nullptr ? fl_value_new_null() : value);
  }
  return map;
}

FlValue* Str(const char* text) { return fl_value_new_string(text); }

FlValue* Bytes(const std::string& data) {
  return fl_value_new_uint8_list(reinterpret_cast<const uint8_t*>(data.data()),
                                 data.size());
}

std::string BytesOf(FlValue* value) {
  EXPECT_EQ(fl_value_get_type(value), FL_VALUE_TYPE_UINT8_LIST);
  return std::string(
      reinterpret_cast<const char*>(fl_value_get_uint8_list(value)),
      fl_value_get_length(value));
}

GError* NewError(GQuark domain, int code) {
  return g_error_new_literal(domain, code, "boom");
}

}  // namespace

// --- Error mapping ---

TEST(MapGError, CancelledIsAuthFailed) {
  g_autoptr(GError) error = NewError(G_IO_ERROR, G_IO_ERROR_CANCELLED);
  VaultError result = MapGError(error, error_code::kUnknown, "Unlock");
  EXPECT_EQ(result.code, "authFailed");
  EXPECT_EQ(result.message, "Unlock: boom");
  EXPECT_EQ(result.native_status, G_IO_ERROR_CANCELLED);
  EXPECT_EQ(result.native_type, "g-io-error-quark");
}

TEST(MapGError, LockedIsDeviceLocked) {
  g_autoptr(GError) error = NewError(SECRET_ERROR, SECRET_ERROR_IS_LOCKED);
  EXPECT_EQ(MapGError(error, error_code::kUnknown, "Read").code,
            "deviceLocked");
}

TEST(MapGError, UnreachableServiceIsKeystoreUnavailable) {
  for (int code : {G_DBUS_ERROR_SERVICE_UNKNOWN, G_DBUS_ERROR_NAME_HAS_NO_OWNER,
                   G_DBUS_ERROR_NO_SERVER, G_DBUS_ERROR_DISCONNECTED,
                   G_DBUS_ERROR_ACCESS_DENIED, G_DBUS_ERROR_TIMEOUT,
                   G_DBUS_ERROR_SPAWN_SERVICE_NOT_FOUND}) {
    g_autoptr(GError) error = NewError(G_DBUS_ERROR, code);
    EXPECT_EQ(MapGError(error, error_code::kUnknown, "Open").code,
              "keystoreUnavailable")
        << code;
  }
  g_autoptr(GError) io = NewError(G_IO_ERROR, G_IO_ERROR_NOT_FOUND);
  EXPECT_EQ(MapGError(io, error_code::kUnknown, "Open").code,
            "keystoreUnavailable");
}

TEST(MapGError, OtherErrorsUseTheFallback) {
  g_autoptr(GError) error = NewError(G_DBUS_ERROR, G_DBUS_ERROR_FAILED);
  VaultError result = MapGError(error, error_code::kDeviceLocked, "Unlock");
  EXPECT_EQ(result.code, "deviceLocked");
  EXPECT_EQ(result.native_type, "g-dbus-error-quark");
  g_autoptr(GError) protocol = NewError(SECRET_ERROR, SECRET_ERROR_PROTOCOL);
  EXPECT_EQ(MapGError(protocol, error_code::kUnknown, "Read").code, "unknown");
}

TEST(MapGError, NoErrorKeepsTheFallbackAndMessage) {
  VaultError result = MapGError(nullptr, error_code::kAuthFailed, "Refused");
  EXPECT_EQ(result.code, "authFailed");
  EXPECT_EQ(result.message, "Refused");
  EXPECT_FALSE(result.native_status.has_value());
  EXPECT_TRUE(result.native_type.empty());
}

TEST(IsValidUtf8, AllowsNulAndRejectsBadBytes) {
  EXPECT_TRUE(IsValidUtf8(""));
  EXPECT_TRUE(IsValidUtf8(std::string("a\0b", 3)));
  EXPECT_TRUE(IsValidUtf8(std::string("\0", 1)));
  EXPECT_TRUE(IsValidUtf8(u8"значение 値 🔐"));
  EXPECT_FALSE(IsValidUtf8("\xff"));
  EXPECT_FALSE(IsValidUtf8(std::string("ok\0\xc3", 4)));
}

// --- Method-channel arguments ---

TEST(ParseRequest, ReadsKeyAndOptions) {
  g_autoptr(FlValue) args = Map({{"key", Str("k")},
                                 {"namespace", Str("app")},
                                 {"collection", Str("session")}});
  std::optional<Request> request = ParseRequest("getValue", args);
  ASSERT_TRUE(request.has_value());
  EXPECT_EQ(request->method, Method::kGetValue);
  EXPECT_EQ(request->key, "k");
  EXPECT_EQ(request->options.store, "app");
  EXPECT_EQ(request->options.collection, "session");
}

TEST(ParseRequest, NullNamespaceUsesTheApplicationId) {
  g_autoptr(GApplication) application = g_application_new(
      "io.example.crossvault_test", G_APPLICATION_DEFAULT_FLAGS);
  g_application_set_default(application);
  g_autoptr(FlValue) args =
      Map({{"key", Str("k")}, {"namespace", nullptr}, {"collection", nullptr}});
  std::optional<Request> request = ParseRequest("existsKey", args);
  g_application_set_default(nullptr);
  ASSERT_TRUE(request.has_value());
  EXPECT_EQ(request->options.store, "io.example.crossvault_test");
  EXPECT_EQ(request->options.collection, "default");
  EXPECT_FALSE(DefaultStore().empty());
}

TEST(ParseRequest, SetValueKeepsNulBytes) {
  const std::string value("a\0b", 3);
  g_autoptr(FlValue) args =
      Map({{"key", Str("k")}, {"value", Bytes(value)}, {"namespace", Str("s")}});
  std::optional<Request> request = ParseRequest("setValue", args);
  ASSERT_TRUE(request.has_value());
  EXPECT_EQ(request->method, Method::kSetValue);
  EXPECT_EQ(request->value, value);

  g_autoptr(FlValue) empty =
      Map({{"key", Str("k")}, {"value", Bytes("")}, {"namespace", Str("s")}});
  EXPECT_EQ(ParseRequest("setValue", empty)->value, "");

  g_autoptr(FlValue) text =
      Map({{"key", Str("k")}, {"value", Str("v")}, {"namespace", Str("s")}});
  EXPECT_EQ(ParseRequest("setValue", text)->value, "v");
}

TEST(ParseRequest, PrefixIsOptional) {
  g_autoptr(FlValue) with_prefix =
      Map({{"keyPrefix", Str("a:")}, {"namespace", Str("s")}});
  EXPECT_EQ(ParseRequest("readAll", with_prefix)->key_prefix, "a:");
  g_autoptr(FlValue) without =
      Map({{"keyPrefix", nullptr}, {"namespace", Str("s")}});
  std::optional<Request> request = ParseRequest("deleteAll", without);
  EXPECT_EQ(request->method, Method::kDeleteAll);
  EXPECT_FALSE(request->key_prefix.has_value());
}

TEST(ParseRequest, UnknownMethodIsNotImplemented) {
  g_autoptr(FlValue) args = Map({});
  EXPECT_FALSE(ParseRequest("getPlatformVersion", args).has_value());
}

void ExpectInvalid(const char* method, FlValue* args) {
  try {
    ParseRequest(method, args);
    ADD_FAILURE() << method << " accepted bad arguments";
  } catch (const VaultError& error) {
    EXPECT_EQ(error.code, "invalidArgument") << error.message;
  }
}

TEST(ParseRequest, BadArgumentsAreInvalidArgument) {
  ExpectInvalid("getValue", nullptr);
  g_autoptr(FlValue) list = fl_value_new_list();
  ExpectInvalid("getValue", list);
  g_autoptr(FlValue) no_key = Map({{"namespace", Str("s")}});
  ExpectInvalid("getValue", no_key);
  g_autoptr(FlValue) int_key =
      Map({{"key", fl_value_new_int(1)}, {"namespace", Str("s")}});
  ExpectInvalid("existsKey", int_key);
  g_autoptr(FlValue) no_value = Map({{"key", Str("k")}, {"namespace", Str("s")}});
  ExpectInvalid("setValue", no_value);
  g_autoptr(FlValue) bad_utf8 = Map(
      {{"key", Str("k")}, {"value", Bytes("\xff")}, {"namespace", Str("s")}});
  ExpectInvalid("setValue", bad_utf8);
  g_autoptr(FlValue) empty_store = Map({{"key", Str("k")}, {"namespace", Str("")}});
  ExpectInvalid("getValue", empty_store);
  g_autoptr(FlValue) empty_collection = Map(
      {{"key", Str("k")}, {"namespace", Str("s")}, {"collection", Str("")}});
  ExpectInvalid("getValue", empty_collection);
}

// --- Method-channel responses ---

FlValue* ResultOf(FlMethodResponse* response) {
  EXPECT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
  return fl_method_success_response_get_result(
      FL_METHOD_SUCCESS_RESPONSE(response));
}

TEST(ToMethodResponse, NullBoolAndBytes) {
  Response null_response;
  g_autoptr(FlMethodResponse) null_result = ToMethodResponse(null_response);
  EXPECT_EQ(fl_value_get_type(ResultOf(null_result)), FL_VALUE_TYPE_NULL);

  Response flag;
  flag.kind = Response::Kind::kBool;
  flag.flag = true;
  g_autoptr(FlMethodResponse) flag_result = ToMethodResponse(flag);
  EXPECT_TRUE(fl_value_get_bool(ResultOf(flag_result)));

  Response bytes;
  bytes.kind = Response::Kind::kBytes;
  bytes.bytes = std::string("x\0y", 3);
  g_autoptr(FlMethodResponse) bytes_result = ToMethodResponse(bytes);
  EXPECT_EQ(BytesOf(ResultOf(bytes_result)), std::string("x\0y", 3));
}

TEST(ToMethodResponse, MapOfBytes) {
  Response response;
  response.kind = Response::Kind::kMap;
  response.map = {{"a", "1"}, {u8"ключ", std::string("\0", 1)}};
  g_autoptr(FlMethodResponse) fl_response = ToMethodResponse(response);
  FlValue* map = ResultOf(fl_response);
  ASSERT_EQ(fl_value_get_type(map), FL_VALUE_TYPE_MAP);
  EXPECT_EQ(fl_value_get_length(map), 2u);
  EXPECT_EQ(BytesOf(fl_value_lookup_string(map, "a")), "1");
  EXPECT_EQ(BytesOf(fl_value_lookup_string(map, u8"ключ")),
            std::string("\0", 1));
}

TEST(ToMethodResponse, ErrorWithDetails) {
  Response response;
  response.kind = Response::Kind::kError;
  response.error.code = "dataCorrupted";
  response.error.message = "bad";
  response.error.native_status = 7;
  response.error.native_type = "secret-error";
  response.error.unreadable_keys = {"a", "b"};
  g_autoptr(FlMethodResponse) fl_response = ToMethodResponse(response);
  ASSERT_TRUE(FL_IS_METHOD_ERROR_RESPONSE(fl_response));
  auto* error = FL_METHOD_ERROR_RESPONSE(fl_response);
  EXPECT_STREQ(fl_method_error_response_get_code(error), "dataCorrupted");
  EXPECT_STREQ(fl_method_error_response_get_message(error), "bad");
  FlValue* details = fl_method_error_response_get_details(error);
  ASSERT_NE(details, nullptr);
  EXPECT_EQ(fl_value_get_int(fl_value_lookup_string(details, "nativeStatus")),
            7);
  EXPECT_STREQ(
      fl_value_get_string(fl_value_lookup_string(details, "nativeType")),
      "secret-error");
  FlValue* keys = fl_value_lookup_string(details, "unreadableKeys");
  ASSERT_EQ(fl_value_get_length(keys), 2u);
  EXPECT_STREQ(fl_value_get_string(fl_value_get_list_value(keys, 1)), "b");
}

TEST(ToMethodResponse, ErrorWithoutDetails) {
  Response response;
  response.kind = Response::Kind::kError;
  response.error.code = "authFailed";
  response.error.message = "refused";
  g_autoptr(FlMethodResponse) fl_response = ToMethodResponse(response);
  auto* error = FL_METHOD_ERROR_RESPONSE(fl_response);
  FlValue* details = fl_method_error_response_get_details(error);
  EXPECT_TRUE(details == nullptr ||
              fl_value_get_type(details) == FL_VALUE_TYPE_NULL);
}

// --- Serialization ---

TEST(SerialWorker, RunsTasksInOrderOneAtATimeOffTheCallerThread) {
  std::vector<int> order;
  std::mutex mutex;
  std::atomic<int> running{0};
  std::atomic<int> most{0};
  std::atomic<bool> on_caller{false};
  const std::thread::id caller = std::this_thread::get_id();
  {
    SerialWorker worker;
    for (int i = 0; i < 50; i++) {
      worker.Post([&, i] {
        const int now = ++running;
        int seen = most.load();
        while (now > seen && !most.compare_exchange_weak(seen, now)) {
        }
        if (std::this_thread::get_id() == caller) on_caller = true;
        std::this_thread::sleep_for(std::chrono::microseconds(200));
        {
          std::lock_guard<std::mutex> lock(mutex);
          order.push_back(i);
        }
        --running;
      });
    }
  }  // The destructor runs the queued tasks, then joins.
  ASSERT_EQ(order.size(), 50u);
  for (int i = 0; i < 50; i++) EXPECT_EQ(order[i], i);
  EXPECT_EQ(most.load(), 1);
  EXPECT_FALSE(on_caller.load());
}

TEST(SerialWorker, SharedIsOneInstance) {
  EXPECT_EQ(&SerialWorker::Shared(), &SerialWorker::Shared());
}

// --- Against a real Secret Service ---

class SecretServiceTest : public ::testing::Test {
 protected:
  void SetUp() override {
    if (!Enabled("CROSSVAULT_TEST_SECRET_SERVICE")) {
      GTEST_SKIP() << "Set CROSSVAULT_TEST_SECRET_SERVICE=1 to run.";
    }
    store_ = "crossvault_native_test_" + std::to_string(getpid());
    Clear();
  }

  void TearDown() override {
    if (!store_.empty()) Clear();
  }

  void Clear() {
    for (const char* collection : {"default", "session"}) {
      Response response = Run(Method::kDeleteAll, "", "", collection);
      ASSERT_EQ(response.kind, Response::Kind::kNull) << response.error.message;
    }
    Run(Method::kDeleteAll, "", "", "default", store_ + "_other");
  }

  Response Run(Method method, const std::string& key = "",
               const std::string& value = "",
               const std::string& collection = "default",
               const std::string& store = "",
               std::optional<std::string> prefix = std::nullopt) {
    Request request;
    request.method = method;
    request.options.store = store.empty() ? store_ : store;
    request.options.collection = collection;
    request.key = key;
    request.value = value;
    request.key_prefix = std::move(prefix);
    return Execute(request);
  }

  void ExpectOk(const Response& response) {
    EXPECT_NE(response.kind, Response::Kind::kError)
        << response.error.code << ": " << response.error.message;
  }

  std::string store_;
};

TEST_F(SecretServiceTest, SetGetExistsDelete) {
  EXPECT_FALSE(Run(Method::kExistsKey, "k").flag);
  EXPECT_EQ(Run(Method::kGetValue, "k").kind, Response::Kind::kNull);

  const std::string value("v1\0x", 4);
  ExpectOk(Run(Method::kSetValue, "k", value));
  Response read = Run(Method::kGetValue, "k");
  ASSERT_EQ(read.kind, Response::Kind::kBytes) << read.error.message;
  EXPECT_EQ(read.bytes, value);
  EXPECT_TRUE(Run(Method::kExistsKey, "k").flag);

  ExpectOk(Run(Method::kSetValue, "k", "v2"));
  EXPECT_EQ(Run(Method::kGetValue, "k").bytes, "v2");

  ExpectOk(Run(Method::kDeleteValue, "k"));
  EXPECT_EQ(Run(Method::kGetValue, "k").kind, Response::Kind::kNull);
  ExpectOk(Run(Method::kDeleteValue, "k"));
}

TEST_F(SecretServiceTest, EmptyValueDiffersFromMissing) {
  ExpectOk(Run(Method::kSetValue, "empty", ""));
  EXPECT_TRUE(Run(Method::kExistsKey, "empty").flag);
  Response read = Run(Method::kGetValue, "empty");
  EXPECT_EQ(read.kind, Response::Kind::kBytes);
  EXPECT_EQ(read.bytes, "");
}

TEST_F(SecretServiceTest, ReadAllAndDeleteAllUseThePrefix) {
  ExpectOk(Run(Method::kSetValue, "account:1:token", "a"));
  ExpectOk(Run(Method::kSetValue, "account:1:db", "b"));
  ExpectOk(Run(Method::kSetValue, "account:10:token", "c"));
  ExpectOk(Run(Method::kSetValue, "Account:1:case", "d"));

  Response some = Run(Method::kReadAll, "", "", "default", "", "account:1:");
  ASSERT_EQ(some.kind, Response::Kind::kMap) << some.error.message;
  EXPECT_EQ(some.map, (std::map<std::string, std::string>{
                          {"account:1:token", "a"}, {"account:1:db", "b"}}));
  EXPECT_EQ(Run(Method::kReadAll).map.size(), 4u);

  ExpectOk(Run(Method::kDeleteAll, "", "", "default", "", "account:1:"));
  EXPECT_EQ(Run(Method::kReadAll).map,
            (std::map<std::string, std::string>{{"account:10:token", "c"},
                                                {"Account:1:case", "d"}}));
}

TEST_F(SecretServiceTest, StoresAndCollectionsAreIsolated) {
  const std::string other = store_ + "_other";
  ExpectOk(Run(Method::kSetValue, "k", "main"));
  ExpectOk(Run(Method::kSetValue, "k", "other", "default", other));
  ExpectOk(Run(Method::kSetValue, "k", "session", "session"));

  EXPECT_EQ(Run(Method::kGetValue, "k").bytes, "main");
  EXPECT_EQ(Run(Method::kGetValue, "k", "", "default", other).bytes, "other");
  EXPECT_EQ(Run(Method::kGetValue, "k", "", "session").bytes, "session");

  ExpectOk(Run(Method::kDeleteAll));
  EXPECT_EQ(Run(Method::kGetValue, "k").kind, Response::Kind::kNull);
  EXPECT_EQ(Run(Method::kGetValue, "k", "", "default", other).bytes, "other");
  EXPECT_EQ(Run(Method::kReadAll, "", "", "session").map,
            (std::map<std::string, std::string>{{"k", "session"}}));
}

TEST_F(SecretServiceTest, ItemLayoutIsTheDocumentedOne) {
  ExpectOk(Run(Method::kSetValue, u8"ключ/🔑", "secret"));

  GError* error = nullptr;
  SecretService* service =
      secret_service_get_sync(SECRET_SERVICE_OPEN_SESSION, nullptr, &error);
  ASSERT_NE(service, nullptr) << error->message;
  g_autoptr(GHashTable) attributes =
      g_hash_table_new(g_str_hash, g_str_equal);
  g_hash_table_insert(attributes, const_cast<char*>("xdg:schema"),
                      const_cast<char*>("io.alexmelnyk.crossvault"));
  g_hash_table_insert(attributes, const_cast<char*>("store"),
                      const_cast<char*>(store_.c_str()));
  GList* items = secret_service_search_sync(
      service, nullptr, attributes,
      static_cast<SecretSearchFlags>(SECRET_SEARCH_ALL |
                                     SECRET_SEARCH_LOAD_SECRETS),
      nullptr, &error);
  ASSERT_EQ(error, nullptr) << error->message;
  ASSERT_EQ(g_list_length(items), 1u);
  auto* item = SECRET_ITEM(items->data);
  g_autoptr(GHashTable) found = secret_item_get_attributes(item);
  EXPECT_STREQ(static_cast<const char*>(g_hash_table_lookup(found, "key")),
               u8"ключ/🔑");
  EXPECT_STREQ(
      static_cast<const char*>(g_hash_table_lookup(found, "xdg:schema")),
      "io.alexmelnyk.crossvault");
  g_autofree gchar* label = secret_item_get_label(item);
  EXPECT_EQ(std::string(label), store_ + u8":ключ/🔑");
  SecretValue* secret = secret_item_get_secret(item);
  ASSERT_NE(secret, nullptr);
  EXPECT_STREQ(secret_value_get_text(secret), "secret");
  EXPECT_STREQ(secret_value_get_content_type(secret), "text/plain");
  secret_value_unref(secret);
  g_list_free_full(items, g_object_unref);
  g_object_unref(service);
}

TEST_F(SecretServiceTest, InvalidUtf8IsDataCorrupted) {
  ExpectOk(Run(Method::kSetValue, "good", "ok"));
  // Another program wrote bytes that are not UTF-8 under our schema.
  GError* error = nullptr;
  const SecretSchema schema = {
      "io.alexmelnyk.crossvault",
      SECRET_SCHEMA_NONE,
      {{"store", SECRET_SCHEMA_ATTRIBUTE_STRING},
       {"key", SECRET_SCHEMA_ATTRIBUTE_STRING},
       {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
  };
  SecretValue* value =
      secret_value_new("\xff\xfe", 2, "application/octet-stream");
  const gboolean stored = secret_password_store_binary_sync(
      &schema, SECRET_COLLECTION_DEFAULT, "bad", value, nullptr, &error,
      "store", store_.c_str(), "key", "bad", nullptr);
  secret_value_unref(value);
  ASSERT_TRUE(stored) << error->message;

  Response read = Run(Method::kGetValue, "bad");
  ASSERT_EQ(read.kind, Response::Kind::kError);
  EXPECT_EQ(read.error.code, "dataCorrupted");
  EXPECT_THAT(read.error.unreadable_keys, ElementsAre("bad"));

  Response all = Run(Method::kReadAll);
  ASSERT_EQ(all.kind, Response::Kind::kError);
  EXPECT_EQ(all.error.code, "dataCorrupted");
  EXPECT_THAT(all.error.unreadable_keys, ElementsAre("bad"));
  EXPECT_THAT(all.error.message, HasSubstr("1 value"));

  EXPECT_TRUE(Run(Method::kExistsKey, "bad").flag);
  ExpectOk(Run(Method::kDeleteAll));
  EXPECT_FALSE(Run(Method::kExistsKey, "bad").flag);
}

TEST_F(SecretServiceTest, MissingCollection) {
  const char* missing = "crossvault-missing";
  EXPECT_EQ(Run(Method::kGetValue, "k", "", missing).kind,
            Response::Kind::kNull);
  EXPECT_FALSE(Run(Method::kExistsKey, "k", "", missing).flag);
  ExpectOk(Run(Method::kDeleteAll, "", "", missing));
  EXPECT_TRUE(Run(Method::kReadAll, "", "", missing).map.empty());
  Response write = Run(Method::kSetValue, "k", "v", missing);
  ASSERT_EQ(write.kind, Response::Kind::kError);
  EXPECT_EQ(write.error.code, "invalidArgument");

  const char* path = "/org/freedesktop/secrets/collection/crossvault_missing";
  EXPECT_EQ(Run(Method::kGetValue, "k", "", path).kind, Response::Kind::kNull);
  EXPECT_EQ(Run(Method::kSetValue, "k", "v", path).error.code,
            "invalidArgument");
}

TEST_F(SecretServiceTest, LargeValue) {
  std::string big;
  for (int i = 0; i < 512 * 1024; i++) big += u8"ž";
  ExpectOk(Run(Method::kSetValue, "huge", big));
  EXPECT_EQ(Run(Method::kGetValue, "huge").bytes, big);
}

// --- Without a Secret Service ---

TEST(NoSecretService, EveryMethodIsKeystoreUnavailable) {
  if (!Enabled("CROSSVAULT_TEST_NO_SECRET_SERVICE")) {
    GTEST_SKIP() << "Set CROSSVAULT_TEST_NO_SECRET_SERVICE=1 to run.";
  }
  for (Method method : {Method::kExistsKey, Method::kGetValue,
                        Method::kSetValue, Method::kDeleteValue,
                        Method::kReadAll, Method::kDeleteAll}) {
    Request request;
    request.method = method;
    request.options.store = "crossvault_native_test";
    request.key = "k";
    request.value = "v";
    Response response = Execute(request);
    ASSERT_EQ(response.kind, Response::Kind::kError);
    EXPECT_EQ(response.error.code, "keystoreUnavailable")
        << response.error.message;
    EXPECT_FALSE(response.error.native_type.empty());
  }
}

}  // namespace test
}  // namespace crossvault_linux
