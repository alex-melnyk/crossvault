// Tests for the flutter_secure_storage import on Linux. Items are written in
// flutter_secure_storage's layout (see
// crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md). Tests that need a running,
// unlocked Secret Service run only with CROSSVAULT_TEST_SECRET_SERVICE=1 and
// remove everything they create.

#include <flutter_linux/flutter_linux.h>
#include <gtest/gtest.h>
#include <libsecret/secret.h>
#include <unistd.h>

#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "crossvault_linux_plugin_private.h"
#include "fss_json.h"
#include "fss_linux.h"
#include "vault.h"

namespace crossvault_linux {
namespace test {
namespace {

using Values = std::map<std::string, std::string>;

bool SecretServiceEnabled() {
  const gchar* value = g_getenv("CROSSVAULT_TEST_SECRET_SERVICE");
  return value != nullptr && strcmp(value, "1") == 0;
}

std::string Json(const Values& values) {
  return crossvault_fss_json::SerializeObject(values);
}

FlValue* Args(std::initializer_list<std::pair<const char*, FlValue*>> entries) {
  FlValue* map = fl_value_new_map();
  for (const auto& [name, value] : entries) fl_value_set_string_take(map, name, value);
  return map;
}

const Values kValues{
    {"token", "abc123"},
    {"empty", ""},
    {"\xD0\xBA\xD0\xBB\xD1\x8E\xD1\x87 \xF0\x9F\x94\x91",
     "line\nbreak \"quoted\" \\ \xF0\x9F\x94\x90 " + std::string(3000, 'x')},
};

}  // namespace

// --- Merge ---

TEST(FssMerge, ReadsOneItem) {
  const fss::ReadResult result = fss::Merge({{true, Json(kValues)}});
  EXPECT_EQ(result.values, kValues);
  EXPECT_TRUE(result.failures.empty());
}

TEST(FssMerge, NoItemsIsEmpty) {
  EXPECT_TRUE(fss::Merge({}).values.empty());
}

TEST(FssMerge, TheCurrentSchemaWins) {
  const fss::ReadResult result = fss::Merge({
      {false, Json({{"a", "old"}, {"b", "only old"}})},
      {true, Json({{"a", "new"}})},
  });
  EXPECT_EQ(result.values, (Values{{"a", "new"}, {"b", "only old"}}));
}

TEST(FssMerge, ALockedItemIsDeviceLocked) {
  try {
    fss::Merge({{true, std::nullopt}});
    FAIL();
  } catch (const VaultError& error) {
    EXPECT_EQ(error.code, error_code::kDeviceLocked);
  }
}

TEST(FssMerge, NoJsonObjectIsDataCorrupted) {
  try {
    fss::Merge({{true, "not json"}});
    FAIL();
  } catch (const VaultError& error) {
    EXPECT_EQ(error.code, error_code::kDataCorrupted);
  }
  // A bad item next to a good one is skipped.
  EXPECT_EQ(fss::Merge({{true, "[]"}, {false, Json({{"a", "1"}})}}).values,
            (Values{{"a", "1"}}));
}

TEST(FssMerge, InvalidUtf8IsAFailure) {
  const fss::ReadResult result =
      fss::Merge({{true, Json({{"bad", "\xC3"}, {"good", "ok"}})}});
  EXPECT_EQ(result.values, (Values{{"good", "ok"}}));
  ASSERT_EQ(result.failures.count("bad"), 1u);
  EXPECT_EQ(result.failures.at("bad").code, error_code::kDataCorrupted);
}

TEST(FssMerge, ParsesNlohmannOutput) {
  // flutter_secure_storage_linux writes with nlohmann::json::dump().
  const fss::ReadResult result = fss::Merge(
      {{true, "{\"a\":\"\\u0001\xC3\xA9\\\"\",\"b\":\"\\\\\"}"}});
  EXPECT_EQ(result.values, (Values{{"a", "\x01\xC3\xA9\""}, {"b", "\\"}}));
}

TEST(FssNames, MatchFlutterSecureStorage) {
  EXPECT_EQ(fss::SchemaName("com.example.app"),
            "com.example.app/FlutterSecureStorage");
  EXPECT_EQ(fss::Account("com.example.app"), "com.example.app.secureStorage");
}

// --- Method channel ---

TEST(FssParseRequest, ReadsTheApplicationIdAndKeys) {
  g_autoptr(FlValue) read = Args({{"fssLinuxApplicationId", fl_value_new_string("com.example.app")}});
  const auto request = ParseRequest("fssReadAll", read);
  ASSERT_TRUE(request.has_value());
  EXPECT_EQ(request->method, Method::kFssReadAll);
  EXPECT_EQ(request->fss_application_id, "com.example.app");

  FlValue* keys = fl_value_new_list();
  fl_value_append_take(keys, fl_value_new_string("a"));
  fl_value_append_take(keys, fl_value_new_string("b"));
  g_autoptr(FlValue) del = Args({{"fssLinuxApplicationId", fl_value_new_string("id")},
                                 {"fssKeys", keys}});
  const auto delete_request = ParseRequest("fssDelete", del);
  ASSERT_TRUE(delete_request.has_value());
  EXPECT_EQ(delete_request->fss_keys, (std::vector<std::string>{"a", "b"}));
}

TEST(FssParseRequest, UsesTheGApplicationId) {
  g_autoptr(GApplication) application = g_application_new(
      "io.example.crossvault_fss_test", G_APPLICATION_DEFAULT_FLAGS);
  g_application_set_default(application);
  g_autoptr(FlValue) args = fl_value_new_map();
  EXPECT_EQ(ParseRequest("fssReadAll", args)->fss_application_id,
            "io.example.crossvault_fss_test");
  g_application_set_default(nullptr);
}

TEST(FssParseRequest, RejectsBadArguments) {
  g_autoptr(FlValue) no_keys = Args({{"fssLinuxApplicationId", fl_value_new_string("id")}});
  EXPECT_THROW(ParseRequest("fssDelete", no_keys), VaultError);
  g_autoptr(FlValue) empty_id = Args({{"fssLinuxApplicationId", fl_value_new_string("")}});
  EXPECT_THROW(ParseRequest("fssReadAll", empty_id), VaultError);
}

TEST(FssToMethodResponse, SendsValuesAndFailures) {
  Response response;
  response.kind = Response::Kind::kFss;
  response.map = {{"k", std::string("a\0b", 3)}};
  VaultError failure;
  failure.code = error_code::kDataCorrupted;
  failure.message = "bad";
  response.failures = {{"x", failure}};
  g_autoptr(FlMethodResponse) method_response = ToMethodResponse(response);
  FlValue* result = fl_method_success_response_get_result(
      FL_METHOD_SUCCESS_RESPONSE(method_response));
  FlValue* values = fl_value_lookup_string(result, "values");
  FlValue* value = fl_value_lookup_string(values, "k");
  ASSERT_EQ(fl_value_get_type(value), FL_VALUE_TYPE_UINT8_LIST);
  EXPECT_EQ(fl_value_get_length(value), 3u);
  FlValue* failures = fl_value_lookup_string(result, "failures");
  FlValue* x = fl_value_lookup_string(failures, "x");
  EXPECT_STREQ(fl_value_get_string(fl_value_lookup_string(x, "code")),
               "dataCorrupted");
}

// --- Secret Service ---

class FssSecretServiceTest : public ::testing::Test {
 protected:
  void SetUp() override {
    if (!SecretServiceEnabled()) {
      GTEST_SKIP() << "Set CROSSVAULT_TEST_SECRET_SERVICE=1 to run.";
    }
    app_id_ = "io.example.crossvault_fss_" + std::to_string(getpid());
    Clear();
  }

  void TearDown() override {
    if (!app_id_.empty()) Clear();
  }

  // Writes an item as flutter_secure_storage_linux does, with
  // `schema_name` as its xdg:schema.
  void Store(const std::string& schema_name, const Values& values) {
    const std::string account = fss::Account(app_id_);
    const SecretSchema schema = {
        schema_name.c_str(),
        SECRET_SCHEMA_NONE,
        {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING},
         {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
    };
    GHashTable* attributes = g_hash_table_new(g_str_hash, g_str_equal);
    g_hash_table_insert(attributes, const_cast<char*>("account"),
                        const_cast<char*>(account.c_str()));
    g_autoptr(GError) error = nullptr;
    const std::string json = Json(values);
    ASSERT_TRUE(secret_password_storev_sync(
        &schema, attributes, SECRET_COLLECTION_DEFAULT,
        fss::SchemaName(app_id_).c_str(), json.c_str(), nullptr, &error))
        << (error ? error->message : "");
    g_hash_table_unref(attributes);
  }

  void Clear() {
    const std::string account = fss::Account(app_id_);
    const SecretSchema schema = {
        "any",
        SECRET_SCHEMA_DONT_MATCH_NAME,
        {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING},
         {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
    };
    GHashTable* attributes = g_hash_table_new(g_str_hash, g_str_equal);
    g_hash_table_insert(attributes, const_cast<char*>("account"),
                        const_cast<char*>(account.c_str()));
    for (int i = 0; i < 10; ++i) {
      g_autoptr(GError) error = nullptr;
      if (!secret_password_clearv_sync(&schema, attributes, nullptr, &error)) break;
    }
    g_hash_table_unref(attributes);
  }

  Response Run(Method method, std::vector<std::string> keys = {}) {
    Request request;
    request.method = method;
    request.fss_application_id = app_id_;
    request.fss_keys = std::move(keys);
    return Execute(request);
  }

  std::string app_id_;
};

TEST_F(FssSecretServiceTest, ReadsAndDeletes) {
  EXPECT_EQ(Run(Method::kFssReadAll).kind, Response::Kind::kFss);
  EXPECT_TRUE(Run(Method::kFssReadAll).map.empty());

  Store(fss::SchemaName(app_id_), kValues);
  Response read = Run(Method::kFssReadAll);
  ASSERT_EQ(read.kind, Response::Kind::kFss) << read.error.message;
  EXPECT_EQ(read.map, kValues);

  ASSERT_EQ(Run(Method::kFssDelete, {"token", "missing"}).kind,
            Response::Kind::kNull);
  Values rest = kValues;
  rest.erase("token");
  EXPECT_EQ(Run(Method::kFssReadAll).map, rest);

  std::vector<std::string> all;
  for (const auto& [key, value] : rest) all.push_back(key);
  ASSERT_EQ(Run(Method::kFssDelete, all).kind, Response::Kind::kNull);
  EXPECT_TRUE(Run(Method::kFssReadAll).map.empty());
}

TEST_F(FssSecretServiceTest, MergesItemsWithAWrongSchema) {
  Store("garbage.schema", {{"a", "old"}, {"b", "from the old item"}});
  Store(fss::SchemaName(app_id_), {{"a", "new"}});
  Response read = Run(Method::kFssReadAll);
  ASSERT_EQ(read.kind, Response::Kind::kFss) << read.error.message;
  EXPECT_EQ(read.map, (Values{{"a", "new"}, {"b", "from the old item"}}));

  ASSERT_EQ(Run(Method::kFssDelete, {"a", "b"}).kind, Response::Kind::kNull);
  EXPECT_TRUE(Run(Method::kFssReadAll).map.empty());
}

}  // namespace test
}  // namespace crossvault_linux
