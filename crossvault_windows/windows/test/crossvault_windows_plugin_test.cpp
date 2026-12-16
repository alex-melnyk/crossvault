// Unit tests for the Windows storage layer and the method-channel glue.
//
// Build them with the example app (it sets include_crossvault_windows_tests)
// and run build\windows\x64\plugins\crossvault_windows\Debug\
// crossvault_windows_test.exe. They use a temporary directory, their own
// namespaces and Credential Manager targets, and remove everything they
// create.

#include <windows.h>
#include <dpapi.h>
#include <ncrypt.h>
#include <wincred.h>

#include <flutter/method_call.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <fstream>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "crossvault_windows_plugin.h"
#include "legacy_v1_plugin.h"
#include "vault.h"
#include "vault_internal.h"

namespace crossvault_windows {
namespace test {

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

std::wstring Wide(const std::string& s) { return internal::Utf8ToWide(s); }

std::wstring TempRoot() {
  wchar_t buffer[MAX_PATH];
  GetTempPathW(MAX_PATH, buffer);
  return std::wstring(buffer) + L"crossvault_test_" +
         std::to_wstring(GetCurrentProcessId());
}

void RemoveTree(const std::wstring& path) {
  WIN32_FIND_DATAW data;
  HANDLE find = FindFirstFileW((path + L"\\*").c_str(), &data);
  if (find != INVALID_HANDLE_VALUE) {
    do {
      const std::wstring name = data.cFileName;
      if (name == L"." || name == L"..") continue;
      const std::wstring child = path + L"\\" + name;
      if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
        RemoveTree(child);
      } else {
        SetFileAttributesW(child.c_str(), FILE_ATTRIBUTE_NORMAL);
        DeleteFileW(child.c_str());
      }
    } while (FindNextFileW(find, &data));
    FindClose(find);
  }
  RemoveDirectoryW(path.c_str());
}

std::vector<std::wstring> ListDirectory(const std::wstring& path) {
  std::vector<std::wstring> names;
  WIN32_FIND_DATAW data;
  HANDLE find = FindFirstFileW((path + L"\\*").c_str(), &data);
  if (find == INVALID_HANDLE_VALUE) return names;
  do {
    const std::wstring name = data.cFileName;
    if (name != L"." && name != L"..") names.push_back(name);
  } while (FindNextFileW(find, &data));
  FindClose(find);
  return names;
}

std::string ReadFileBytes(const std::wstring& path) {
  std::ifstream in(path, std::ios::binary);
  return std::string(std::istreambuf_iterator<char>(in), {});
}

void WriteFileBytes(const std::wstring& path, const std::string& data) {
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  out.write(data.data(), static_cast<std::streamsize>(data.size()));
}

bool CredentialExists(const std::wstring& target, std::wstring* user = nullptr) {
  PCREDENTIALW credential = nullptr;
  if (!CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &credential)) return false;
  if (user != nullptr) {
    *user = credential->UserName ? credential->UserName : L"";
  }
  CredFree(credential);
  return true;
}

void DeleteCredentials(const std::wstring& prefix) {
  DWORD count = 0;
  PCREDENTIALW* credentials = nullptr;
  if (!CredEnumerateW((prefix + L"*").c_str(), 0, &count, &credentials)) return;
  std::vector<std::wstring> targets;
  for (DWORD i = 0; i < count; ++i) targets.push_back(credentials[i]->TargetName);
  CredFree(credentials);
  for (const auto& target : targets) {
    CredDeleteW(target.c_str(), CRED_TYPE_GENERIC, 0);
  }
}

bool TpmKeyExists(const std::wstring& name) {
  NCRYPT_PROV_HANDLE provider = 0;
  if (NCryptOpenStorageProvider(&provider, MS_PLATFORM_CRYPTO_PROVIDER, 0) !=
      ERROR_SUCCESS) {
    return false;
  }
  NCRYPT_KEY_HANDLE key = 0;
  const bool exists = NCryptOpenKey(provider, &key, name.c_str(), 0,
                                    NCRYPT_SILENT_FLAG) == ERROR_SUCCESS;
  if (exists) NCryptFreeObject(key);
  NCryptFreeObject(provider);
  return exists;
}

// Runs `body` and returns the VaultError it throws (code "none" if none).
template <typename Body>
VaultError Catch(Body body) {
  try {
    body();
  } catch (const VaultError& error) {
    return error;
  }
  VaultError none;
  none.code = "none";
  return none;
}

legacy_v1::CallResult V1Set(const std::string& prefix, const std::string& key,
                            const std::string& value, bool use_tpm = false) {
  EncodableMap args{{EncodableValue("key"), EncodableValue(key)},
                    {EncodableValue("value"), EncodableValue(value)},
                    {EncodableValue("persist"), EncodableValue("localMachine")},
                    {EncodableValue("useTPM"), EncodableValue(use_tpm)}};
  // 1.x sent no prefix when the app passed no WindowsOptions.
  if (!prefix.empty()) args[EncodableValue("prefix")] = EncodableValue(prefix);
  return legacy_v1::Call("setValue", args);
}

legacy_v1::CallResult V1Get(const std::string& prefix, const std::string& key) {
  EncodableMap args{{EncodableValue("key"), EncodableValue(key)},
                    {EncodableValue("prefix"), EncodableValue(prefix)}};
  return legacy_v1::Call("getValue", args);
}

class VaultTest : public ::testing::Test {
 protected:
  void SetUp() override {
    static std::atomic<int> counter{0};
    root_ = TempRoot();
    name_space_ = "cvtest_" + std::to_string(GetCurrentProcessId()) + "_" +
                  std::to_string(counter++);
    options_.name_space = name_space_;
    options_.storage_directory = root_;
    options_.app_id = L"crossvault_test\\unit_tests";
  }

  void TearDown() override {
    DeleteCredentials(Wide(name_space_) + L":");
    for (const auto& ns : cleanup_namespaces_) DeleteCredentials(Wide(ns) + L":");
    for (const auto& name : tpm_keys_) DeleteTpmKey(name);
    RemoveTree(root_);
  }

  StoreOptions Options(const std::string& suffix = "") {
    StoreOptions options = options_;
    if (!suffix.empty()) {
      options.name_space = name_space_ + suffix;
      cleanup_namespaces_.push_back(options.name_space);
    }
    return options;
  }

  std::wstring ItemPath(const StoreOptions& options, const std::string& key) {
    return StoreDirectory(options) + L"\\" + ItemFileName(key);
  }

  std::wstring root_;
  std::string name_space_;
  StoreOptions options_;
  std::vector<std::wstring> tpm_keys_;
  std::vector<std::string> cleanup_namespaces_;
};

// ---- DPAPI file store ----------------------------------------------------

TEST_F(VaultTest, RoundTripsValues) {
  const StoreOptions o = Options();
  EXPECT_FALSE(GetValue(o, "k").has_value());
  EXPECT_FALSE(ExistsKey(o, "k"));

  SetValue(o, "k", "v1");
  EXPECT_EQ(GetValue(o, "k"), "v1");
  EXPECT_TRUE(ExistsKey(o, "k"));
  SetValue(o, "k", "v2");
  EXPECT_EQ(GetValue(o, "k"), "v2");

  SetValue(o, "empty", "");
  EXPECT_TRUE(ExistsKey(o, "empty"));
  EXPECT_EQ(GetValue(o, "empty"), "");

  const std::string unicode_key = u8"ключ/鍵/\U0001F511";
  const std::string unicode_value =
      std::string(u8"знач \U0001F510 ") + std::string(1, '\0') + "end";
  SetValue(o, unicode_key, unicode_value);
  EXPECT_EQ(GetValue(o, unicode_key), unicode_value);

  std::string huge;
  for (int i = 0; i < 512 * 1024; ++i) huge += u8"ž";  // 1 MB of UTF-8
  SetValue(o, "huge", huge);
  EXPECT_EQ(GetValue(o, "huge"), huge);

  DeleteValue(o, "k");
  EXPECT_FALSE(GetValue(o, "k").has_value());
  DeleteValue(o, "k");  // deleting a missing key succeeds
}

TEST_F(VaultTest, FileLayoutMatchesStorageLayoutDoc) {
  const StoreOptions o = Options();
  SetValue(o, "db_passphrase", "s3cret");

  // <storageDirectory>\<namespace>\<sha256(key)>.cvlt
  EXPECT_EQ(StoreDirectory(o), root_ + L"\\" + Wide(name_space_));
  EXPECT_EQ(ItemFileName("abc"),
            L"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad.cvlt");
  const std::string blob = ReadFileBytes(ItemPath(o, "db_passphrase"));
  ASSERT_FALSE(blob.empty());

  // CryptUnprotectData with entropy "crossvault:<namespace>".
  const std::string entropy = "crossvault:" + name_space_;
  DATA_BLOB in{static_cast<DWORD>(blob.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(blob.data()))};
  DATA_BLOB salt{static_cast<DWORD>(entropy.size()),
                 reinterpret_cast<BYTE*>(const_cast<char*>(entropy.data()))};
  DATA_BLOB out{};
  ASSERT_TRUE(CryptUnprotectData(&in, nullptr, &salt, nullptr, nullptr,
                                 CRYPTPROTECT_UI_FORBIDDEN, &out));
  const std::string plain(reinterpret_cast<char*>(out.pbData), out.cbData);
  LocalFree(out.pbData);

  std::string expected = "CVLT";
  expected += '\x01';  // version
  expected += '\x00';  // flags
  expected += std::string("\x0d\x00\x00\x00", 4);  // key length 13
  expected += "db_passphrase";
  expected += "s3cret";
  EXPECT_EQ(plain, expected);

  // Without the entropy the blob does not open.
  DATA_BLOB out2{};
  EXPECT_FALSE(CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr,
                                  CRYPTPROTECT_UI_FORBIDDEN, &out2));

  // Only the item and the lock file are in the store; no temp file is left.
  auto names = ListDirectory(StoreDirectory(o));
  std::sort(names.begin(), names.end());
  ASSERT_EQ(names.size(), 2u);
  EXPECT_EQ(names[0], L".lock");
  EXPECT_EQ(names[1], ItemFileName("db_passphrase"));
}

TEST_F(VaultTest, DefaultDirectoryIsUnderLocalAppData) {
  StoreOptions o = Options();
  o.storage_directory.clear();
  wchar_t local[MAX_PATH];
  ASSERT_GT(GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH), 0u);
  EXPECT_EQ(StoreDirectory(o), std::wstring(local) +
                                   L"\\crossvault_test\\unit_tests\\crossvault\\" +
                                   Wide(name_space_));
  // The real app id comes from the executable (no version resource here).
  EXPECT_EQ(AppId(), L"crossvault_windows_test");
}

TEST_F(VaultTest, ItemFromAnotherNamespaceIsCorrupted) {
  const StoreOptions a = Options();
  const StoreOptions b = Options("_b");
  SetValue(a, "k", "secret");
  SetValue(b, "other", "x");  // creates b's directory
  CopyFileW(ItemPath(a, "k").c_str(), ItemPath(b, "k").c_str(), FALSE);
  const VaultError error = Catch([&] { GetValue(b, "k"); });
  EXPECT_EQ(error.code, error_code::kDataCorrupted);
  ASSERT_TRUE(error.native_status.has_value());
  EXPECT_EQ(error.native_type, native_type::kWin32);
}

TEST_F(VaultTest, TamperedFileIsReportedNotDropped) {
  const StoreOptions o = Options();
  SetValue(o, "good", "1");
  SetValue(o, "bad", "2");
  std::string blob = ReadFileBytes(ItemPath(o, "bad"));
  blob[blob.size() / 2] ^= 0x5A;
  WriteFileBytes(ItemPath(o, "bad"), blob);

  EXPECT_EQ(Catch([&] { GetValue(o, "bad"); }).code, error_code::kDataCorrupted);
  EXPECT_TRUE(ExistsKey(o, "bad"));  // exists even if unreadable
  const VaultError error = Catch([&] { ReadAll(o, std::nullopt); });
  EXPECT_EQ(error.code, error_code::kDataCorrupted);
  EXPECT_NE(error.message.find("cannot be decrypted"), std::string::npos);

  // deleteAll with a prefix keeps it (its key is unknown); without removes.
  DeleteAll(o, std::string("go"));
  EXPECT_FALSE(ExistsKey(o, "good"));
  EXPECT_TRUE(ExistsKey(o, "bad"));
  DeleteAll(o, std::nullopt);
  EXPECT_FALSE(ExistsKey(o, "bad"));
  EXPECT_TRUE(ReadAll(o, std::nullopt).empty());
}

TEST_F(VaultTest, ReadAllAndDeleteAllByPrefix) {
  const StoreOptions o = Options();
  const StoreOptions other = Options("_other");
  SetValue(o, "account:1:token", "a");
  SetValue(o, "account:1:db", "b");
  SetValue(o, "account:10:token", "c");
  SetValue(o, "Account:1:case", "d");
  SetValue(other, "account:1:token", "other");

  const auto filtered = ReadAll(o, std::string("account:1:"));
  EXPECT_EQ(filtered, (std::map<std::string, std::string>{
                          {"account:1:token", "a"}, {"account:1:db", "b"}}));
  EXPECT_EQ(ReadAll(o, std::nullopt).size(), 4u);

  DeleteAll(o, std::string("account:1:"));
  EXPECT_EQ(ReadAll(o, std::nullopt),
            (std::map<std::string, std::string>{{"account:10:token", "c"},
                                                {"Account:1:case", "d"}}));
  DeleteAll(o, std::nullopt);
  EXPECT_TRUE(ReadAll(o, std::nullopt).empty());
  EXPECT_EQ(GetValue(other, "account:1:token"), "other");
}

TEST_F(VaultTest, ValidatesKeysAndOptions) {
  StoreOptions o = Options();
  EXPECT_EQ(Catch([&] { SetValue(o, "", "v"); }).code,
            error_code::kInvalidArgument);
  EXPECT_EQ(Catch([&] { SetValue(o, "a\nb", "v"); }).code,
            error_code::kInvalidArgument);
  EXPECT_EQ(Catch([&] { SetValue(o, "a\x7f", "v"); }).code,
            error_code::kInvalidArgument);
  EXPECT_EQ(Catch([&] { SetValue(o, "\xff\xfe", "v"); }).code,
            error_code::kInvalidArgument);
  o.name_space = "a/b";
  EXPECT_EQ(Catch([&] { GetValue(o, "k"); }).code, error_code::kInvalidArgument);
  o.name_space = "..";
  EXPECT_EQ(Catch([&] { GetValue(o, "k"); }).code, error_code::kInvalidArgument);
}

// ---- Concurrency ---------------------------------------------------------

TEST_F(VaultTest, ParallelCallsNeverFail) {
  const StoreOptions o = Options();
  std::atomic<int> failures{0};
  std::vector<std::thread> threads;
  for (int t = 0; t < 4; ++t) {
    threads.emplace_back([&, t] {
      for (int i = 0; i < 50; ++i) {
        const VaultError error = Catch([&] {
          SetValue(o, "shared", std::to_string(t) + ":" + std::to_string(i));
          SetValue(o, "own" + std::to_string(t), std::to_string(i));
          if (!GetValue(o, "shared").has_value()) throw VaultError{"missing"};
          if (GetValue(o, "own" + std::to_string(t)) != std::to_string(i)) {
            throw VaultError{"lost write"};
          }
          ReadAll(o, std::nullopt);
        });
        if (error.code != "none") ++failures;
      }
    });
  }
  for (auto& thread : threads) thread.join();
  EXPECT_EQ(failures.load(), 0);
  EXPECT_EQ(ReadAll(o, std::nullopt).size(), 5u);
}

TEST_F(VaultTest, WaitsForAnotherProcessHoldingTheStore) {
  const StoreOptions o = Options();
  SetValue(o, "k", "v");
  // A second handle on the lock file stands in for another process: locks
  // taken with LockFileEx belong to the handle.
  const std::wstring lock_path = StoreDirectory(o) + L"\\.lock";
  HANDLE other = CreateFileW(lock_path.c_str(), GENERIC_READ | GENERIC_WRITE,
                             FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                             nullptr, OPEN_EXISTING, 0, nullptr);
  ASSERT_NE(other, INVALID_HANDLE_VALUE);
  OVERLAPPED overlapped{};
  ASSERT_TRUE(LockFileEx(other, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &overlapped));

  std::thread releaser([&] {
    Sleep(400);
    OVERLAPPED o2{};
    UnlockFileEx(other, 0, 1, 0, &o2);
  });
  const auto start = std::chrono::steady_clock::now();
  EXPECT_EQ(GetValue(o, "k"), "v");
  const auto waited = std::chrono::steady_clock::now() - start;
  releaser.join();
  CloseHandle(other);
  EXPECT_GE(std::chrono::duration_cast<std::chrono::milliseconds>(waited).count(),
            300);
}

// ---- Migration from 1.x Credential Manager items --------------------------

TEST_F(VaultTest, MigratesV1ItemOnRead) {
  const StoreOptions o = Options();
  // 1,200 UTF-16 code units: close to what 1.x could hold.
  std::string value;
  for (int i = 0; i < 400; ++i) value += u8"aé中";
  const legacy_v1::CallResult written = V1Set(name_space_, "token", value);
  ASSERT_TRUE(written.ok) << written.error_code << " " << written.error_message;
  const std::wstring target = Wide(name_space_) + L":token";
  std::wstring user;
  ASSERT_TRUE(CredentialExists(target, &user));
  EXPECT_EQ(user, L"crossvault");

  EXPECT_TRUE(ExistsKey(o, "token"));  // found in Credential Manager
  EXPECT_EQ(GetValue(o, "token"), value);
  EXPECT_FALSE(CredentialExists(target));  // moved
  EXPECT_FALSE(ReadFileBytes(ItemPath(o, "token")).empty());
  EXPECT_EQ(GetValue(o, "token"), value);  // now from the file
}

TEST_F(VaultTest, MigratesV1ItemsWrittenWithoutWindowsOptions) {
  // 1.x used "io.alexmelnyk.crossvault:<key>" when the app passed no
  // WindowsOptions; 2.x sends namespace "crossvault" by default.
  StoreOptions o = Options();
  o.name_space = "crossvault";
  const std::string key = "cvtest_default_" + std::to_string(GetCurrentProcessId());
  const std::wstring target = L"io.alexmelnyk.crossvault:" + Wide(key);
  ASSERT_TRUE(V1Set("", key, "legacy").ok);
  ASSERT_TRUE(CredentialExists(target));

  EXPECT_EQ(GetValue(o, key), "legacy");
  EXPECT_FALSE(CredentialExists(target));
  DeleteValue(o, key);
  EXPECT_FALSE(GetValue(o, key).has_value());
}

TEST_F(VaultTest, ReadAllMigratesAndDeleteAllRemovesV1Items) {
  const StoreOptions o = Options();
  ASSERT_TRUE(V1Set(name_space_, "acct:1:a", "1").ok);
  ASSERT_TRUE(V1Set(name_space_, "acct:1:b", "2").ok);
  ASSERT_TRUE(V1Set(name_space_, "acct:2:a", "3").ok);
  ASSERT_TRUE(V1Set(name_space_, "empty", "").ok);
  SetValue(o, "acct:1:c", "new");

  EXPECT_EQ(ReadAll(o, std::string("acct:1:")),
            (std::map<std::string, std::string>{
                {"acct:1:a", "1"}, {"acct:1:b", "2"}, {"acct:1:c", "new"}}));
  const std::wstring p = Wide(name_space_) + L":";
  EXPECT_FALSE(CredentialExists(p + L"acct:1:a"));
  EXPECT_TRUE(CredentialExists(p + L"acct:2:a"));  // outside the prefix

  DeleteAll(o, std::string("acct:"));
  EXPECT_FALSE(CredentialExists(p + L"acct:2:a"));
  EXPECT_EQ(ReadAll(o, std::nullopt),
            (std::map<std::string, std::string>{{"empty", ""}}));
  EXPECT_FALSE(CredentialExists(p + L"empty"));
}

TEST_F(VaultTest, DeleteAndOverwriteRemoveV1Copies) {
  const StoreOptions o = Options();
  const std::wstring p = Wide(name_space_) + L":";
  ASSERT_TRUE(V1Set(name_space_, "gone", "old").ok);
  DeleteValue(o, "gone");
  EXPECT_FALSE(CredentialExists(p + L"gone"));
  EXPECT_FALSE(GetValue(o, "gone").has_value());

  ASSERT_TRUE(V1Set(name_space_, "replaced", "old").ok);
  SetValue(o, "replaced", "new");
  EXPECT_FALSE(CredentialExists(p + L"replaced"));
  EXPECT_EQ(GetValue(o, "replaced"), "new");
}

TEST_F(VaultTest, MigrationCanBeTurnedOff) {
  StoreOptions o = Options();
  o.migrate_from_credential_manager = false;
  ASSERT_TRUE(V1Set(name_space_, "k", "legacy").ok);
  EXPECT_FALSE(ExistsKey(o, "k"));
  EXPECT_FALSE(GetValue(o, "k").has_value());
  EXPECT_TRUE(ReadAll(o, std::nullopt).empty());
  DeleteAll(o, std::nullopt);
  EXPECT_TRUE(CredentialExists(Wide(name_space_) + L":k"));
}

TEST_F(VaultTest, MigratesV1TpmItem) {
  if (!IsTpmAvailable()) GTEST_SKIP() << "No TPM on this machine.";
  // Do not touch a CrossvaultTPMKey that a real 1.x app created.
  const bool key_existed = TpmKeyExists(L"CrossvaultTPMKey");
  if (!key_existed) tpm_keys_.push_back(L"CrossvaultTPMKey");

  const legacy_v1::CallResult written =
      V1Set(name_space_, "tpm", u8"tpm value é", /*use_tpm=*/true);
  ASSERT_TRUE(written.ok);
  std::wstring user;
  ASSERT_TRUE(CredentialExists(Wide(name_space_) + L":tpm", &user));
  if (user != L"crossvault_tpm") {
    GTEST_SKIP() << "1.x fell back to plain DPAPI on this machine (an "
                    "existing CrossvaultTPMKey cannot be re-finalized).";
  }
  // 1.x itself reads it back.
  const legacy_v1::CallResult read = V1Get(name_space_, "tpm");
  ASSERT_TRUE(read.ok);
  EXPECT_EQ(std::get<std::string>(read.value), u8"tpm value é");

  EXPECT_EQ(GetValue(Options(), "tpm"), u8"tpm value é");
  EXPECT_FALSE(CredentialExists(Wide(name_space_) + L":tpm"));

  // A 1.x TPM item whose key is gone is reported, not returned as "".
  ASSERT_TRUE(V1Set(name_space_, "tpm2", "x", true).ok);
  ASSERT_TRUE(CredentialExists(Wide(name_space_) + L":tpm2", &user));
  if (!key_existed && user == L"crossvault_tpm") {
    DeleteTpmKey(L"CrossvaultTPMKey");
    EXPECT_EQ(Catch([&] { GetValue(Options(), "tpm2"); }).code,
              error_code::kKeyInvalidated);
    EXPECT_TRUE(CredentialExists(Wide(name_space_) + L":tpm2"));  // kept
  }
}

// ---- Credential Manager backend -----------------------------------------

TEST_F(VaultTest, CredentialManagerBackendKeepsThe1xFormat) {
  StoreOptions o = Options();
  o.backend = Backend::kCredentialManager;
  SetValue(o, "k", u8"été");
  // 1.x reads what 2.x wrote.
  const legacy_v1::CallResult read = V1Get(name_space_, "k");
  ASSERT_TRUE(read.ok);
  EXPECT_EQ(std::get<std::string>(read.value), u8"été");
  EXPECT_EQ(GetValue(o, "k"), u8"été");

  SetValue(o, "max", std::string(1280, 'x'));  // 2560 bytes as UTF-16
  EXPECT_EQ(GetValue(o, "max"), std::string(1280, 'x'));
  const VaultError error =
      Catch([&] { SetValue(o, "big", std::string(1281, 'x')); });
  EXPECT_EQ(error.code, error_code::kValueTooLarge);
  EXPECT_FALSE(ExistsKey(o, "big"));
  SetValue(o, "max", std::string(10, 'y'));
  EXPECT_EQ(Catch([&] { SetValue(o, "max", std::string(4000, 'z')); }).code,
            error_code::kValueTooLarge);
  EXPECT_EQ(GetValue(o, "max"), std::string(10, 'y'));  // not truncated

  SetValue(o, "empty", "");
  EXPECT_EQ(GetValue(o, "empty"), "");
  EXPECT_EQ(ReadAll(o, std::nullopt).size(), 3u);
  DeleteAll(o, std::string("ma"));
  EXPECT_EQ(ReadAll(o, std::nullopt).size(), 2u);
  DeleteValue(o, "k");
  EXPECT_FALSE(GetValue(o, "k").has_value());

  o.use_tpm = true;
  EXPECT_EQ(Catch([&] { SetValue(o, "k", "v"); }).code, error_code::kUnsupported);
}

// ---- TPM -------------------------------------------------------------------

TEST_F(VaultTest, TpmProtectsLargeValuesPerStore) {
  StoreOptions o = Options();
  o.use_tpm = true;
  if (!IsTpmAvailable()) {
    EXPECT_EQ(Catch([&] { SetValue(o, "k", "v"); }).code,
              error_code::kKeystoreUnavailable);
    GTEST_SKIP() << "No TPM on this machine.";
  }
  StoreOptions b = Options("_b");
  b.use_tpm = true;
  tpm_keys_.push_back(TpmKeyName(o));
  tpm_keys_.push_back(TpmKeyName(b));
  EXPECT_EQ(TpmKeyName(o),
            L"crossvault:crossvault_test\\unit_tests:" + Wide(name_space_));

  std::string big;
  for (int i = 0; i < 64 * 1024; ++i) big.push_back("abcdefghij"[i % 10]);
  SetValue(o, "big", big);
  SetValue(o, "empty", "");
  SetValue(b, "big", "b");
  EXPECT_TRUE(TpmKeyExists(TpmKeyName(o)));
  EXPECT_TRUE(TpmKeyExists(TpmKeyName(b)));
  EXPECT_NE(TpmKeyName(o), TpmKeyName(b));

  EXPECT_EQ(GetValue(o, "big"), big);
  EXPECT_EQ(GetValue(o, "empty"), "");
  StoreOptions plain_reader = o;
  plain_reader.use_tpm = false;  // reads follow the stored format
  EXPECT_EQ(GetValue(plain_reader, "big"), big);
  EXPECT_EQ(ReadAll(o, std::nullopt).size(), 2u);

  // The flag is set in the envelope and the value is not in clear text.
  const std::string blob = ReadFileBytes(ItemPath(o, "big"));
  DATA_BLOB in{static_cast<DWORD>(blob.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(blob.data()))};
  const std::string entropy = StoreEntropy(o);
  DATA_BLOB salt{static_cast<DWORD>(entropy.size()),
                 reinterpret_cast<BYTE*>(const_cast<char*>(entropy.data()))};
  DATA_BLOB out{};
  ASSERT_TRUE(CryptUnprotectData(&in, nullptr, &salt, nullptr, nullptr,
                                 CRYPTPROTECT_UI_FORBIDDEN, &out));
  const std::string plain(reinterpret_cast<char*>(out.pbData), out.cbData);
  LocalFree(out.pbData);
  EXPECT_EQ(plain[5], '\x01');
  EXPECT_EQ(plain.find("abcdefghij"), std::string::npos);

  // A tampered TPM payload is reported.
  {
    internal::FileStore files(StoreDirectory(o), StoreEntropy(o));
    internal::Envelope envelope = *files.Read("empty");
    envelope.payload.back() ^= 0x01;
    files.Write(envelope);
  }
  EXPECT_EQ(Catch([&] { GetValue(o, "empty"); }).code, error_code::kDataCorrupted);

  // Losing the TPM key loses the values, loudly.
  ASSERT_TRUE(DeleteTpmKey(TpmKeyName(o)));
  EXPECT_EQ(Catch([&] { GetValue(o, "big"); }).code, error_code::kKeyInvalidated);
  const VaultError all = Catch([&] { ReadAll(o, std::string("b")); });
  EXPECT_EQ(all.code, error_code::kKeyInvalidated);
  EXPECT_EQ(all.unreadable_keys, std::vector<std::string>{"big"});
  EXPECT_EQ(GetValue(b, "big"), "b");  // the other store has its own key
}

// ---- Windows Hello (requireAuthentication) ---------------------------------

// Stands in for Windows Hello: one software secret per key name.
class FakeHello : public HelloProvider {
 public:
  HelloSecret Unlock(const std::wstring& name, const std::string& challenge,
                     bool create) override {
    ++unlocks;
    last_name = name;
    last_challenge = challenge;
    if (error) throw *error;
    auto it = keys.find(name);
    if (it == keys.end()) {
      if (!create) {
        throw internal::MakeError(error_code::kKeyInvalidated, "no Hello key");
      }
      ++created;
      it = keys.emplace(name, "public-key-" + std::to_string(created)).first;
    }
    return DeriveHelloSecret(it->second, "signature-of-" + challenge);
  }

  // Windows Hello was reset: the next write makes a new key.
  void Reset() { keys.clear(); }

  int unlocks = 0;
  int created = 0;
  std::wstring last_name;
  std::string last_challenge;
  std::optional<VaultError> error;
  std::map<std::wstring, std::string> keys;
};

VaultError AuthError(const char* code) {
  return internal::MakeError(code, "fake");
}

std::string DecryptedEnvelope(const StoreOptions& o, const std::wstring& path) {
  const std::string blob = ReadFileBytes(path);
  DATA_BLOB in{static_cast<DWORD>(blob.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(blob.data()))};
  const std::string entropy = StoreEntropy(o);
  DATA_BLOB salt{static_cast<DWORD>(entropy.size()),
                 reinterpret_cast<BYTE*>(const_cast<char*>(entropy.data()))};
  DATA_BLOB out{};
  if (!CryptUnprotectData(&in, nullptr, &salt, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    return "";
  }
  const std::string plain(reinterpret_cast<char*>(out.pbData), out.cbData);
  LocalFree(out.pbData);
  return plain;
}

TEST_F(VaultTest, ProtectedValuesUnlockOncePerCall) {
  FakeHello hello;
  StoreOptions o = Options();
  o.hello = &hello;
  StoreOptions protect = o;
  protect.require_authentication = true;

  SetValue(protect, "token", "secret");
  EXPECT_EQ(hello.unlocks, 1);
  EXPECT_EQ(hello.created, 1);
  EXPECT_EQ(hello.last_name, HelloKeyName(o));
  EXPECT_EQ(HelloKeyName(o), TpmKeyName(o));
  EXPECT_EQ(hello.last_challenge, "crossvault-hello-v1:" + name_space_);

  // existsKey and deleteValue never unlock; reads unlock once.
  EXPECT_TRUE(ExistsKey(o, "token"));
  EXPECT_EQ(hello.unlocks, 1);
  EXPECT_EQ(GetValue(o, "token"), "secret");
  EXPECT_EQ(hello.unlocks, 2);

  SetValue(protect, "token2", "");
  SetValue(o, "plain", "p");
  EXPECT_EQ(hello.unlocks, 3);
  const auto all = ReadAll(o, std::nullopt);
  EXPECT_EQ(hello.unlocks, 4);
  EXPECT_EQ(all, (std::map<std::string, std::string>{
                     {"plain", "p"}, {"token", "secret"}, {"token2", ""}}));
  EXPECT_EQ(ReadAll(o, std::string("pl")).size(), 1u);
  EXPECT_EQ(hello.unlocks, 4);

  // The envelope says Hello, and the value is not in clear text.
  const std::string plain = DecryptedEnvelope(o, ItemPath(o, "token"));
  ASSERT_GT(plain.size(), 6u);
  EXPECT_EQ(plain[5], '\x02');
  EXPECT_EQ(plain.find("secret"), std::string::npos);

  // A plain write replaces a protected value with a plain one.
  SetValue(o, "token", "now plain");
  EXPECT_EQ(DecryptedEnvelope(o, ItemPath(o, "token"))[5], '\x00');
  DeleteValue(o, "token2");
  DeleteAll(o, std::nullopt);
  EXPECT_EQ(hello.unlocks, 4);  // none of these unlock
}

TEST_F(VaultTest, ProtectedValuesFailClosed) {
  FakeHello hello;
  StoreOptions o = Options();
  StoreOptions protect = o;
  protect.require_authentication = true;

  // No Hello at all: nothing is written.
  EXPECT_EQ(Catch([&] { SetValue(protect, "k", "v"); }).code,
            error_code::kKeystoreUnavailable);
  EXPECT_FALSE(ExistsKey(o, "k"));

  o.hello = &hello;
  protect.hello = &hello;
  hello.error = AuthError(error_code::kKeystoreUnavailable);
  EXPECT_EQ(Catch([&] { SetValue(protect, "k", "v"); }).code,
            error_code::kKeystoreUnavailable);
  EXPECT_FALSE(ExistsKey(o, "k"));
  hello.error.reset();

  SetValue(protect, "k", "v");
  SetValue(o, "plain", "p");

  // Cancelled: the whole call fails, the data stays.
  hello.error = AuthError(error_code::kAuthFailed);
  EXPECT_EQ(Catch([&] { GetValue(o, "k"); }).code, error_code::kAuthFailed);
  EXPECT_EQ(Catch([&] { ReadAll(o, std::nullopt); }).code,
            error_code::kAuthFailed);
  EXPECT_EQ(Catch([&] { SetValue(protect, "k", "w"); }).code,
            error_code::kAuthFailed);
  EXPECT_EQ(GetValue(o, "plain"), "p");
  hello.error.reset();
  EXPECT_EQ(GetValue(o, "k"), "v");

  // A reader without Hello cannot open a protected value.
  StoreOptions no_hello = Options();
  EXPECT_EQ(Catch([&] { GetValue(no_hello, "k"); }).code,
            error_code::kKeystoreUnavailable);

  // The platform thread's provider defers to a worker.
  hello.error = AuthError(error_code::kNeedsHello);
  EXPECT_EQ(Catch([&] { ReadAll(o, std::nullopt); }).code,
            error_code::kNeedsHello);
  hello.error.reset();

  // The Credential Manager backend has no protected values.
  StoreOptions credentials = protect;
  credentials.backend = Backend::kCredentialManager;
  EXPECT_EQ(Catch([&] { SetValue(credentials, "k", "v"); }).code,
            error_code::kInvalidArgument);
}

TEST_F(VaultTest, HelloResetInvalidatesProtectedValues) {
  FakeHello hello;
  StoreOptions o = Options();
  o.hello = &hello;
  StoreOptions protect = o;
  protect.require_authentication = true;
  SetValue(protect, "a", "1");
  SetValue(protect, "b", "2");
  SetValue(o, "plain", "p");

  hello.Reset();
  EXPECT_EQ(Catch([&] { GetValue(o, "a"); }).code, error_code::kKeyInvalidated);
  const VaultError all = Catch([&] { ReadAll(o, std::nullopt); });
  EXPECT_EQ(all.code, error_code::kKeyInvalidated);
  std::vector<std::string> unreadable = all.unreadable_keys;
  std::sort(unreadable.begin(), unreadable.end());
  EXPECT_EQ(unreadable, (std::vector<std::string>{"a", "b"}));
  const int unlocks = hello.unlocks;
  ReadAll(o, std::string("pl"));  // no protected value: no unlock
  EXPECT_EQ(hello.unlocks, unlocks);

  // A write makes a new key; values of the old one stay invalidated.
  SetValue(protect, "c", "3");
  EXPECT_EQ(hello.created, 2);
  EXPECT_EQ(GetValue(o, "c"), "3");
  EXPECT_EQ(Catch([&] { GetValue(o, "a"); }).code, error_code::kKeyInvalidated);
  DeleteValue(o, "a");
  DeleteValue(o, "b");
  EXPECT_EQ(ReadAll(o, std::nullopt).size(), 2u);

  // Tampering is still dataCorrupted.
  {
    internal::FileStore files(StoreDirectory(o), StoreEntropy(o));
    internal::Envelope envelope = *files.Read("c");
    envelope.payload.back() ^= 0x01;
    files.Write(envelope);
  }
  EXPECT_EQ(Catch([&] { GetValue(o, "c"); }).code, error_code::kDataCorrupted);
}

TEST_F(VaultTest, HelloAndTpmCombine) {
  if (!IsTpmAvailable()) GTEST_SKIP() << "No TPM on this machine.";
  FakeHello hello;
  StoreOptions o = Options();
  o.hello = &hello;
  o.use_tpm = true;
  tpm_keys_.push_back(TpmKeyName(o));
  StoreOptions protect = o;
  protect.require_authentication = true;
  SetValue(protect, "k", "both");
  EXPECT_EQ(DecryptedEnvelope(o, ItemPath(o, "k"))[5], '\x03');
  EXPECT_EQ(GetValue(o, "k"), "both");
}

TEST(HelloSecretTest, DerivesFromKeyAndSignature) {
  const HelloSecret a = DeriveHelloSecret("public", "signature");
  EXPECT_EQ(a.key_id.size(), 8u);
  EXPECT_EQ(a.aes_key.size(), 32u);
  EXPECT_EQ(a.key_id, internal::Sha256("public").substr(0, 8));
  EXPECT_EQ(a.aes_key, internal::Sha256("crossvault-hello-v1signature"));
  EXPECT_NE(DeriveHelloSecret("public", "other").aes_key, a.aes_key);
  EXPECT_NE(DeriveHelloSecret("other", "signature").key_id, a.key_id);
  EXPECT_EQ(Catch([&] { internal::HelloKeyIdOf("short"); }).code,
            error_code::kDataCorrupted);
}

// ---- Method channel --------------------------------------------------------

struct ChannelResult {
  bool ok = false;
  bool not_implemented = false;
  EncodableValue value;
  std::string code;
  EncodableValue details;
};

ChannelResult Invoke(const std::string& method, EncodableMap args) {
  ChannelResult out;
  CrossvaultWindowsPlugin plugin;
  plugin.HandleMethodCall(
      flutter::MethodCall<EncodableValue>(
          method, std::make_unique<EncodableValue>(std::move(args))),
      std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
          [&](const EncodableValue* value) {
            out.ok = true;
            if (value) out.value = *value;
          },
          [&](const std::string& code, const std::string&,
              const EncodableValue* details) {
            out.code = code;
            if (details) out.details = *details;
          },
          [&] { out.not_implemented = true; }));
  return out;
}

TEST_F(VaultTest, ChannelUsesTheContractKeys) {
  const std::string dir = internal::WideToUtf8(root_);
  auto args = [&](EncodableMap extra) {
    EncodableMap map{
        {EncodableValue("namespace"), EncodableValue(name_space_)},
        {EncodableValue("backend"), EncodableValue("dpapiFile")},
        {EncodableValue("migrateFromCredentialManager"), EncodableValue(true)},
        {EncodableValue("storageDirectory"), EncodableValue(dir)},
        {EncodableValue("persist"), EncodableValue("localMachine")},
        {EncodableValue("useTPM"), EncodableValue(false)},
    };
    for (auto& [k, v] : extra) map[k] = v;
    return map;
  };
  const EncodableValue key("key");
  const EncodableValue value("value");

  EXPECT_TRUE(Invoke("setValue", args({{key, EncodableValue("a:1")},
                                       {value, EncodableValue("x")}})).ok);
  EXPECT_TRUE(Invoke("setValue", args({{key, EncodableValue("b:1")},
                                       {value, EncodableValue("")}})).ok);
  // The namespace argument picks the directory.
  EXPECT_FALSE(ReadFileBytes(root_ + L"\\" + Wide(name_space_) + L"\\" +
                             ItemFileName("a:1"))
                   .empty());

  ChannelResult got = Invoke("getValue", args({{key, EncodableValue("a:1")}}));
  EXPECT_EQ(std::get<std::string>(got.value), "x");
  got = Invoke("getValue", args({{key, EncodableValue("missing")}}));
  EXPECT_TRUE(got.ok);
  EXPECT_TRUE(got.value.IsNull());
  got = Invoke("existsKey", args({{key, EncodableValue("b:1")}}));
  EXPECT_TRUE(std::get<bool>(got.value));

  got = Invoke("readAll",
               args({{EncodableValue("keyPrefix"), EncodableValue("a:")}}));
  const auto& map = std::get<EncodableMap>(got.value);
  ASSERT_EQ(map.size(), 1u);
  EXPECT_EQ(std::get<std::string>(map.at(EncodableValue("a:1"))), "x");
  got = Invoke("readAll", args({{EncodableValue("keyPrefix"), EncodableValue()}}));
  EXPECT_EQ(std::get<EncodableMap>(got.value).size(), 2u);

  EXPECT_TRUE(Invoke("deleteAll",
                     args({{EncodableValue("keyPrefix"), EncodableValue("a:")}}))
                  .ok);
  got = Invoke("readAll", args({}));
  EXPECT_EQ(std::get<EncodableMap>(got.value).size(), 1u);
  EXPECT_TRUE(Invoke("deleteValue", args({{key, EncodableValue("b:1")}})).ok);

  // Errors carry the contract code and native details.
  got = Invoke("getValue", args({{key, EncodableValue("")}}));
  EXPECT_EQ(got.code, "invalidArgument");
  got = Invoke("setValue", args({{key, EncodableValue("k")},
                                 {value, EncodableValue("v")},
                                 {EncodableValue("persist"),
                                  EncodableValue("enterprise")}}));
  EXPECT_EQ(got.code, "invalidArgument");
  got = Invoke("getValue", args({{key, EncodableValue("k")},
                                 {EncodableValue("storageDirectory"),
                                  EncodableValue("relative\\dir")}}));
  EXPECT_EQ(got.code, "invalidArgument");
  got = Invoke("setValue", args({{key, EncodableValue("k")},
                                 {value, EncodableValue(std::string(2000, 'x'))},
                                 {EncodableValue("backend"),
                                  EncodableValue("credentialManager")}}));
  EXPECT_EQ(got.code, "valueTooLarge");

  Invoke("setValue", args({{key, EncodableValue("c")}, {value, EncodableValue("v")}}));
  WriteFileBytes(ItemPath(Options(), "c"), "garbage");
  got = Invoke("getValue", args({{key, EncodableValue("c")}}));
  EXPECT_EQ(got.code, "dataCorrupted");
  const auto& details = std::get<EncodableMap>(got.details);
  EXPECT_TRUE(details.count(EncodableValue("nativeStatus")));
  EXPECT_EQ(std::get<std::string>(details.at(EncodableValue("nativeType"))), "Win32");

  EXPECT_TRUE(Invoke("unknownMethod", args({})).not_implemented);
}

TEST_F(VaultTest, ChannelAuthenticationArguments) {
  const std::string dir = internal::WideToUtf8(root_);
  auto args = [&](const char* level) {
    return EncodableMap{
        {EncodableValue("namespace"), EncodableValue(name_space_)},
        {EncodableValue("storageDirectory"), EncodableValue(dir)},
        {EncodableValue("key"), EncodableValue("k")},
        {EncodableValue("value"), EncodableValue("v")},
        {EncodableValue("requireAuthentication"), EncodableValue(level)},
        {EncodableValue("promptReason"), EncodableValue("Unlock")},
    };
  };
  // Windows Hello cannot insist on biometrics.
  EXPECT_EQ(Invoke("setValue", args("biometricOnly")).code, "unsupported");
  EXPECT_EQ(Invoke("setValue", args("faceId")).code, "invalidArgument");
  // Reads ignore the argument; plain values never need Hello.
  EXPECT_TRUE(Invoke("setValue", args("none")).ok);
  ChannelResult got = Invoke("getValue", args("biometricOnly"));
  EXPECT_EQ(std::get<std::string>(got.value), "v");
}

TEST(PluginTest, AvailabilityAnswersOnThePlatformThread) {
  ChannelResult out;
  bool answered = false;
  CrossvaultWindowsPlugin plugin;
  const DWORD thread = GetCurrentThreadId();
  DWORD answered_on = 0;
  plugin.HandleMethodCall(
      flutter::MethodCall<EncodableValue>(
          "authenticationAvailability",
          std::make_unique<EncodableValue>(EncodableMap{})),
      std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
          [&](const EncodableValue* value) {
            answered = true;
            answered_on = GetCurrentThreadId();
            if (value) out.value = *value;
          },
          [&](const std::string& code, const std::string&,
              const EncodableValue*) {
            answered = true;
            out.code = code;
          },
          nullptr));
  const ULONGLONG deadline = GetTickCount64() + 30000;
  MSG message;
  while (!answered && GetTickCount64() < deadline) {
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&message);
      DispatchMessageW(&message);
    }
    Sleep(10);
  }
  ASSERT_TRUE(answered);
  EXPECT_EQ(answered_on, thread);
  const std::string availability = std::get<std::string>(out.value);
  EXPECT_TRUE(availability == "none" || availability == "deviceCredential")
      << availability;
}

}  // namespace
}  // namespace test
}  // namespace crossvault_windows
