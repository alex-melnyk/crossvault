// Tests for the flutter_secure_storage import on Windows. Fixtures are
// written in flutter_secure_storage's formats (see
// crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md) into a temporary directory
// and Credential Manager targets of their own, removed afterwards.

#include <windows.h>
#include <wincred.h>

#include <flutter/method_call.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <gtest/gtest.h>

#include <map>
#include <optional>
#include <memory>
#include <string>
#include <vector>

#include "crossvault_windows_plugin.h"
#include "fss_json.h"
#include "fss_windows.h"
#include "vault_internal.h"

namespace crossvault_windows {
namespace test {
namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

std::wstring TempDirectory() {
  wchar_t buffer[MAX_PATH];
  GetTempPathW(MAX_PATH, buffer);
  return std::wstring(buffer) + L"crossvault_fss_test_" +
         std::to_wstring(GetCurrentProcessId());
}

void RemoveDirectoryTree(const std::wstring& path) {
  WIN32_FIND_DATAW data;
  HANDLE find = FindFirstFileW((path + L"\\*").c_str(), &data);
  if (find != INVALID_HANDLE_VALUE) {
    do {
      const std::wstring name = data.cFileName;
      if (name == L"." || name == L"..") continue;
      const std::wstring child = path + L"\\" + name;
      if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
        RemoveDirectoryTree(child);
      } else {
        DeleteFileW(child.c_str());
      }
    } while (FindNextFileW(find, &data));
    FindClose(find);
  }
  RemoveDirectoryW(path.c_str());
}

void WriteBytes(const std::wstring& path, const std::string& bytes) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  ASSERT_NE(file, INVALID_HANDLE_VALUE);
  DWORD written = 0;
  WriteFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &written,
            nullptr);
  CloseHandle(file);
}

bool FileExists(const std::wstring& path) {
  return GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}

std::string ReadBytes(const std::wstring& path) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) return std::string();
  std::string bytes(GetFileSize(file, nullptr), '\0');
  DWORD read = 0;
  ReadFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &read, nullptr);
  CloseHandle(file);
  return bytes;
}

// A generic credential with the target as the 1.x / 2.x plugin made it.
void WriteCredential(const std::string& target, const std::string& blob) {
  const std::wstring wide = internal::Utf8ToWide(target);
  CREDENTIALW credential{};
  credential.Type = CRED_TYPE_GENERIC;
  credential.TargetName = const_cast<LPWSTR>(wide.c_str());
  credential.CredentialBlobSize = static_cast<DWORD>(blob.size());
  credential.CredentialBlob =
      reinterpret_cast<LPBYTE>(const_cast<char*>(blob.data()));
  credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
  ASSERT_TRUE(CredWriteW(&credential, 0)) << GetLastError();
}

bool CredentialExists(const std::string& target) {
  PCREDENTIALW credential = nullptr;
  const std::wstring wide = internal::Utf8ToWide(target);
  if (!CredReadW(wide.c_str(), CRED_TYPE_GENERIC, 0, &credential)) return false;
  CredFree(credential);
  return true;
}

void DeleteCredential(const std::string& target) {
  CredDeleteW(internal::Utf8ToWide(target).c_str(), CRED_TYPE_GENERIC, 0);
}

class FssWindowsTest : public ::testing::Test {
 protected:
  void SetUp() override {
    directory_ = TempDirectory();
    legacy_directory_ = directory_ + L"\\native";
    RemoveDirectoryTree(directory_);
    CreateDirectoryW(directory_.c_str(), nullptr);
    CreateDirectoryW(legacy_directory_.c_str(), nullptr);
    prefix_ = "crossvault_fss_test_" + std::to_string(GetCurrentProcessId()) +
              fss::kLegacyPrefixSuffix;
    source_.directory = directory_;
    source_.legacy_directories = {legacy_directory_};
    source_.legacy_prefix = prefix_;
  }

  void TearDown() override {
    for (const auto& target : credentials_) DeleteCredential(target);
    RemoveDirectoryTree(directory_);
  }

  std::wstring DataFile() const { return directory_ + L"\\" + fss::kDataFileName; }

  // flutter_secure_storage 9.x to 11.x.
  void WriteDataFile(const std::map<std::string, std::string>& values) {
    WriteBytes(DataFile(),
               fss::internal::Protect(crossvault_fss_json::SerializeObject(values)));
  }

  std::map<std::string, std::string> ReadDataFile() const {
    const std::string blob = ReadBytes(DataFile());
    return *crossvault_fss_json::ParseObject(fss::internal::Unprotect(blob));
  }

  // flutter_secure_storage_windows 2.x.
  std::string LegacyKey() {
    if (legacy_key_.empty()) {
      legacy_key_.assign(16, '\0');
      internal::RandomBytes(legacy_key_.data(), legacy_key_.size());
      Credential("key_" + prefix_, legacy_key_);
    }
    return legacy_key_;
  }

  std::wstring WriteLegacyFile(const std::wstring& directory,
                               const std::string& key,
                               const std::string& value) {
    const std::wstring path =
        directory + L"\\" + fss::internal::LegacyFileName(prefix_ + key);
    WriteBytes(path, fss::internal::EncryptLegacyFile(LegacyKey(), value));
    return path;
  }

  // flutter_secure_storage_windows 1.x.
  void Credential(const std::string& target, const std::string& blob) {
    WriteCredential(target, blob);
    credentials_.push_back(target);
  }

  std::wstring directory_;
  std::wstring legacy_directory_;
  std::string prefix_;
  std::string legacy_key_;
  std::vector<std::string> credentials_;
  fss::Source source_;
};

const std::map<std::string, std::string> kValues{
    {"token", "abc123"},
    {"empty", ""},
    {"\xD0\xBA\xD0\xBB\xD1\x8E\xD1\x87 \xF0\x9F\x94\x91",
     "line\nbreak \"quoted\" \\ tab\t \xF0\x9F\x94\x90 " + std::string(3000, 'x')},
};

TEST_F(FssWindowsTest, ReadsTheDataFile) {
  WriteDataFile(kValues);
  const fss::ReadResult result = fss::Read(source_);
  EXPECT_EQ(result.values, kValues);
  EXPECT_TRUE(result.failures.empty());
}

TEST_F(FssWindowsTest, MissingDataReadsAsEmpty) {
  const fss::ReadResult result = fss::Read(source_);
  EXPECT_TRUE(result.values.empty());
  EXPECT_TRUE(result.failures.empty());
  EXPECT_FALSE(FileExists(DataFile()));
}

TEST_F(FssWindowsTest, AnUndecryptableDataFileThrows) {
  WriteBytes(DataFile(), "not a DPAPI blob");
  EXPECT_THROW(fss::Read(source_), VaultError);
}

TEST_F(FssWindowsTest, ADataFileWithoutAnObjectThrowsDataCorrupted) {
  WriteBytes(DataFile(), fss::internal::Protect("[1, 2]"));
  try {
    fss::Read(source_);
    FAIL();
  } catch (const VaultError& error) {
    EXPECT_EQ(error.code, error_code::kDataCorrupted);
  }
}

TEST_F(FssWindowsTest, ReadsLegacyFilesAndCredentials) {
  WriteLegacyFile(directory_, "file", "from 2.x");
  WriteLegacyFile(legacy_directory_, "native", "from 2.x native dir");
  Credential(prefix_ + "credential", std::string("from 1.x") + '\0');
  // A file in the native directory loses to the one in the main directory.
  WriteLegacyFile(legacy_directory_, "file", "older");

  const fss::ReadResult result = fss::Read(source_);
  EXPECT_EQ(result.values, (std::map<std::string, std::string>{
                               {"file", "from 2.x"},
                               {"native", "from 2.x native dir"},
                               {"credential", "from 1.x"},
                           }));
  EXPECT_TRUE(result.failures.empty());
}

TEST_F(FssWindowsTest, TheDataFileWinsOverLegacyCopies) {
  WriteDataFile({{"k", "current"}});
  WriteLegacyFile(directory_, "k", "file");
  Credential(prefix_ + "k", "credential");
  WriteLegacyFile(directory_, "j", "file");
  Credential(prefix_ + "j", "credential");

  const fss::ReadResult result = fss::Read(source_);
  EXPECT_EQ(result.values, (std::map<std::string, std::string>{
                               {"k", "current"}, {"j", "file"}}));
}

TEST_F(FssWindowsTest, ReportsLegacyFilesWithoutTheirKey) {
  WriteLegacyFile(directory_, "k", "v");
  DeleteCredential("key_" + prefix_);
  const fss::ReadResult result = fss::Read(source_);
  EXPECT_TRUE(result.values.empty());
  ASSERT_EQ(result.failures.count("k"), 1u);
  EXPECT_EQ(result.failures.at("k").code, error_code::kKeyInvalidated);
}

TEST_F(FssWindowsTest, ReportsATamperedLegacyFile) {
  const std::wstring path = WriteLegacyFile(directory_, "k", "value");
  std::string blob = ReadBytes(path);
  blob.back() ^= 1;
  WriteBytes(path, blob);
  const fss::ReadResult result = fss::Read(source_);
  ASSERT_EQ(result.failures.count("k"), 1u);
  EXPECT_EQ(result.failures.at("k").code, error_code::kDataCorrupted);
}

TEST_F(FssWindowsTest, IgnoresOtherPrefixes) {
  const std::string other = "crossvault_fss_other_" + std::to_string(GetCurrentProcessId()) + "_";
  Credential(other + "k", "v");
  WriteBytes(directory_ + L"\\" + fss::internal::LegacyFileName(other + "k"), "x");
  EXPECT_TRUE(fss::Read(source_).values.empty());
}

TEST_F(FssWindowsTest, AnEmptyPrefixSkipsTheLegacyFormats) {
  Credential(prefix_ + "k", "v");
  source_.legacy_prefix.clear();
  EXPECT_TRUE(fss::Read(source_).values.empty());
}

TEST_F(FssWindowsTest, DeleteRemovesOnlyTheGivenKeys) {
  WriteDataFile({{"a", "1"}, {"b", "2"}, {"c", "3"}});
  const std::wstring file = WriteLegacyFile(directory_, "d", "4");
  const std::wstring native = WriteLegacyFile(legacy_directory_, "d", "4");
  Credential(prefix_ + "e", "5");
  Credential(prefix_ + "f", "6");

  fss::Delete(source_, {"a", "c", "d", "e", "missing"});

  EXPECT_EQ(ReadDataFile(), (std::map<std::string, std::string>{{"b", "2"}}));
  EXPECT_FALSE(FileExists(file));
  EXPECT_FALSE(FileExists(native));
  EXPECT_FALSE(CredentialExists(prefix_ + "e"));
  EXPECT_TRUE(CredentialExists(prefix_ + "f"));
  // The 2.x key stays.
  EXPECT_TRUE(CredentialExists("key_" + prefix_));
  EXPECT_EQ(fss::Read(source_).values,
            (std::map<std::string, std::string>{{"b", "2"}, {"f", "6"}}));
}

TEST_F(FssWindowsTest, DeletingTheLastValueRemovesTheDataFile) {
  WriteDataFile({{"a", "1"}});
  fss::Delete(source_, {"a"});
  EXPECT_FALSE(FileExists(DataFile()));
}

TEST_F(FssWindowsTest, DeleteOfMissingKeysLeavesTheFileAlone) {
  WriteDataFile({{"a", "1"}});
  const std::string before = ReadBytes(DataFile());
  fss::Delete(source_, {"zzz"});
  EXPECT_EQ(ReadBytes(DataFile()), before);
}

TEST(FssWindowsInternalTest, SanitizesLikePathProvider) {
  EXPECT_EQ(*fss::internal::SanitizePathProviderName(L"A<b>c:d\"e/f\\g|h?i*j"),
            L"A_b_c_d_e_f_g_h_i_j");
  // Trailing whitespace, then trailing dots, are removed once each.
  EXPECT_EQ(*fss::internal::SanitizePathProviderName(L"Name. . .  "), L"Name. . ");
  EXPECT_EQ(*fss::internal::SanitizePathProviderName(L"Name...  "), L"Name");
  EXPECT_EQ(*fss::internal::SanitizePathProviderName(L" .. "), L" ");
  EXPECT_FALSE(fss::internal::SanitizePathProviderName(L"   ").has_value());
  EXPECT_EQ(fss::internal::SanitizePathProviderName(std::wstring(300, L'a'))->size(),
            255u);
}

TEST(FssWindowsInternalTest, LegacyFileNamesRoundTrip) {
  const std::string key = "p_\xD0\xBA\xF0\x9F\x94\x91";
  const std::wstring name = fss::internal::LegacyFileName(key);
  EXPECT_EQ(name.substr(name.size() - 7), L".secure");
  EXPECT_EQ(*fss::internal::LegacyKeyOfFileName(name), key);
  EXPECT_FALSE(fss::internal::LegacyKeyOfFileName(L"x.txt").has_value());
  EXPECT_FALSE(fss::internal::LegacyKeyOfFileName(L"\x00e9.secure").has_value());
}

TEST(FssWindowsInternalTest, JsonRoundTrips) {
  const auto parsed = crossvault_fss_json::ParseObject(
      crossvault_fss_json::SerializeObject(kValues));
  ASSERT_TRUE(parsed.has_value());
  EXPECT_EQ(*parsed, kValues);
}

TEST(FssWindowsInternalTest, ParsesDartJsonEncodeOutput) {
  // jsonEncode keeps non-ASCII as is; other encoders escape it.
  const auto parsed = crossvault_fss_json::ParseObject(
      " {\"a\":\"\\u00e9\\ud83d\\udd11\\n\\\"\",\"b\":\"\xC3\xA9\", \"n\": 1,"
      " \"o\": {\"x\": [1, \"y\", null, true]}} ");
  ASSERT_TRUE(parsed.has_value());
  EXPECT_EQ(*parsed, (std::map<std::string, std::string>{
                         {"a", "\xC3\xA9\xF0\x9F\x94\x91\n\""},
                         {"b", "\xC3\xA9"},
                     }));
  EXPECT_FALSE(crossvault_fss_json::ParseObject("{\"a\":\"b\"").has_value());
  EXPECT_FALSE(crossvault_fss_json::ParseObject("{\"a\":\"b\"} x").has_value());
  EXPECT_FALSE(crossvault_fss_json::ParseObject("\"a\"").has_value());
  EXPECT_TRUE(crossvault_fss_json::ParseObject("{}")->empty());
}

// ---- Method channel --------------------------------------------------------

struct Reply {
  bool done = false;
  std::optional<EncodableValue> value;
  std::string error_code;
};

Reply Call(const std::string& method, EncodableMap args) {
  Reply reply;
  auto result = std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
      [&reply](const EncodableValue* value) {
        reply.done = true;
        if (value) reply.value = *value;
      },
      [&reply](const std::string& code, const std::string&, const EncodableValue*) {
        reply.done = true;
        reply.error_code = code;
      },
      [&reply]() { reply.done = true; reply.error_code = "notImplemented"; });
  CrossvaultWindowsPlugin plugin;
  plugin.HandleMethodCall(
      flutter::MethodCall<EncodableValue>(
          method, std::make_unique<EncodableValue>(std::move(args))),
      std::move(result));
  return reply;
}

TEST_F(FssWindowsTest, MethodChannelReadsAndDeletes) {
  WriteDataFile({{"a", "1"}});
  WriteLegacyFile(directory_, "bad", "x");
  DeleteCredential("key_" + prefix_);
  const std::string dir = internal::WideToUtf8(directory_);

  Reply read = Call("fssReadAll", EncodableMap{
      {EncodableValue("fssWindowsDirectory"), EncodableValue(dir)},
      {EncodableValue("fssWindowsLegacyPrefix"), EncodableValue(prefix_)},
  });
  ASSERT_TRUE(read.done);
  ASSERT_TRUE(read.error_code.empty()) << read.error_code;
  const auto& map = std::get<EncodableMap>(*read.value);
  const auto& values = std::get<EncodableMap>(map.at(EncodableValue("values")));
  EXPECT_EQ(values.at(EncodableValue("a")), EncodableValue("1"));
  const auto& failures = std::get<EncodableMap>(map.at(EncodableValue("failures")));
  const auto& failure = std::get<EncodableMap>(failures.at(EncodableValue("bad")));
  EXPECT_EQ(failure.at(EncodableValue("code")), EncodableValue("keyInvalidated"));

  Reply deleted = Call("fssDelete", EncodableMap{
      {EncodableValue("fssWindowsDirectory"), EncodableValue(dir)},
      {EncodableValue("fssWindowsLegacyPrefix"), EncodableValue(prefix_)},
      {EncodableValue("fssKeys"), EncodableValue(EncodableList{EncodableValue("a")})},
  });
  ASSERT_TRUE(deleted.done);
  EXPECT_TRUE(deleted.error_code.empty()) << deleted.error_code;
  EXPECT_FALSE(FileExists(DataFile()));
}

TEST_F(FssWindowsTest, MethodChannelRejectsBadArguments) {
  EXPECT_EQ(Call("fssReadAll", EncodableMap{{EncodableValue("fssWindowsDirectory"),
                                             EncodableValue("relative")}})
                .error_code,
            error_code::kInvalidArgument);
  EXPECT_EQ(Call("fssDelete", EncodableMap{}).error_code,
            error_code::kInvalidArgument);
}

}  // namespace
}  // namespace test
}  // namespace crossvault_windows
