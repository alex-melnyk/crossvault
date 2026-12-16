#include "fss_windows.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <shlobj.h>
#include <wincred.h>
#include <wincrypt.h>

#include <cwctype>
#include <fstream>
#include <set>
#include <sstream>

#include "fss_json.h"
#include "vault_internal.h"

namespace crossvault_windows {
namespace fss {

namespace {

using crossvault_windows::internal::MakeError;
using crossvault_windows::internal::Win32Error;

constexpr size_t kLegacyKeyBytes = 16;
constexpr size_t kNonceBytes = 12;
constexpr size_t kTagBytes = 16;
constexpr wchar_t kLegacyExtension[] = L".secure";

std::wstring RoamingAppData() {
  PWSTR path = nullptr;
  const HRESULT result = SHGetKnownFolderPath(FOLDERID_RoamingAppData,
                                              KF_FLAG_DEFAULT, nullptr, &path);
  if (FAILED(result) || path == nullptr) {
    if (path != nullptr) CoTaskMemFree(path);
    throw crossvault_windows::internal::StatusError(
        error_code::kKeystoreUnavailable, "Cannot find %APPDATA%", result,
        native_type::kHresult);
  }
  std::wstring roaming(path);
  CoTaskMemFree(path);
  return roaming;
}

std::wstring ModulePath() {
  std::wstring path(MAX_PATH, L'\0');
  for (;;) {
    const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                            static_cast<DWORD>(path.size()));
    if (length == 0) return std::wstring();
    if (length < path.size()) {
      path.resize(length);
      return path;
    }
    path.resize(path.size() * 2);
  }
}

std::wstring ExecutableBaseName() {
  std::wstring name = ModulePath();
  name = name.substr(name.find_last_of(L"\\/") + 1);
  const size_t dot = name.find_last_of(L'.');
  if (dot != std::wstring::npos) name.resize(dot);
  return name;
}

std::vector<BYTE> VersionInfo() {
  const std::wstring exe = ModulePath();
  DWORD unused = 0;
  const DWORD size = GetFileVersionInfoSizeW(exe.c_str(), &unused);
  if (size == 0) return {};
  std::vector<BYTE> data(size);
  if (!GetFileVersionInfoW(exe.c_str(), 0, size, data.data())) return {};
  return data;
}

// The string up to its first NUL, as path_provider and the native plugin
// read it; nullopt when the version resource has no such value.
std::optional<std::wstring> VersionValue(const std::vector<BYTE>& info,
                                         const wchar_t* block,
                                         const wchar_t* name) {
  if (info.empty()) return std::nullopt;
  const std::wstring query = std::wstring(L"\\StringFileInfo\\") + block + L"\\" + name;
  wchar_t* value = nullptr;
  UINT length = 0;
  if (!VerQueryValueW(info.data(), query.c_str(),
                      reinterpret_cast<void**>(&value), &length) ||
      value == nullptr) {
    return std::nullopt;
  }
  return std::wstring(value, wcsnlen(value, length));
}

std::optional<std::wstring> VersionValue(const std::vector<BYTE>& info,
                                         const wchar_t* name) {
  if (auto value = VersionValue(info, L"040904e4", name)) return value;
  return VersionValue(info, L"040904b0", name);
}

// flutter_secure_storage_windows' native directory-name cleanup.
std::wstring SanitizeNativeName(std::wstring text) {
  for (auto& c : text) {
    if (wcschr(L"\\/:?\"<>|", c) != nullptr && c != L'\0') c = L'_';
  }
  while (!text.empty() && std::iswspace(text.back())) text.pop_back();
  return text;
}

std::wstring Join(const std::wstring& directory, const std::wstring& name) {
  if (!directory.empty() &&
      (directory.back() == L'\\' || directory.back() == L'/')) {
    return directory + name;
  }
  return directory + L"\\" + name;
}

bool SameDirectory(std::wstring a, std::wstring b) {
  while (!a.empty() && (a.back() == L'\\' || a.back() == L'/')) a.pop_back();
  while (!b.empty() && (b.back() == L'\\' || b.back() == L'/')) b.pop_back();
  return CompareStringOrdinal(a.c_str(), -1, b.c_str(), -1, TRUE) == CSTR_EQUAL;
}

// Reads a whole file; nullopt when it does not exist.
std::optional<std::string> ReadFileBytes(const std::wstring& path) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    const DWORD error = GetLastError();
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) {
      return std::nullopt;
    }
    throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                     "Cannot open a flutter_secure_storage file", error);
  }
  std::string bytes;
  char buffer[64 * 1024];
  for (;;) {
    DWORD read = 0;
    if (!ReadFile(file, buffer, sizeof(buffer), &read, nullptr)) {
      const DWORD error = GetLastError();
      CloseHandle(file);
      throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                       "Cannot read a flutter_secure_storage file", error);
    }
    if (read == 0) break;
    bytes.append(buffer, read);
  }
  CloseHandle(file);
  return bytes;
}

void WriteFileAtomically(const std::wstring& path, const std::string& bytes) {
  const std::wstring temporary = path + L".crossvault.tmp";
  HANDLE file = CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    const DWORD error = GetLastError();
    throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                     "Cannot write flutter_secure_storage.dat", error);
  }
  DWORD written = 0;
  const BOOL ok = WriteFile(file, bytes.data(), static_cast<DWORD>(bytes.size()),
                            &written, nullptr) &&
                  written == bytes.size() && FlushFileBuffers(file);
  const DWORD error = ok ? ERROR_SUCCESS : GetLastError();
  CloseHandle(file);
  if (!ok || !MoveFileExW(temporary.c_str(), path.c_str(),
                          MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    const DWORD last = ok ? GetLastError() : error;
    DeleteFileW(temporary.c_str());
    throw Win32Error(crossvault_windows::internal::CodeForWin32(last),
                     "Cannot write flutter_secure_storage.dat", last);
  }
}

void RemoveFile(const std::wstring& path) {
  if (DeleteFileW(path.c_str())) return;
  const DWORD error = GetLastError();
  if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) return;
  throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                   "Cannot delete a flutter_secure_storage file", error);
}

bool IsUtf8(const std::string& text) {
  if (text.empty()) return true;
  return MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                             static_cast<int>(text.size()), nullptr, 0) > 0;
}

// The ANSI-code-page string of a credential target name; the 1.x plugin
// converted its UTF-8 key names to UTF-16 through the ANSI code page.
std::optional<std::string> AnsiToBytes(const std::wstring& wide) {
  if (wide.empty()) return std::string();
  BOOL lossy = FALSE;
  const int size = WideCharToMultiByte(CP_ACP, 0, wide.data(),
                                       static_cast<int>(wide.size()), nullptr,
                                       0, nullptr, &lossy);
  if (size <= 0 || lossy) return std::nullopt;
  std::string out(size, '\0');
  WideCharToMultiByte(CP_ACP, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

std::optional<std::wstring> BytesToAnsi(const std::string& bytes) {
  if (bytes.empty()) return std::wstring();
  const int size = MultiByteToWideChar(CP_ACP, 0, bytes.data(),
                                       static_cast<int>(bytes.size()), nullptr, 0);
  if (size <= 0) return std::nullopt;
  std::wstring out(size, L'\0');
  MultiByteToWideChar(CP_ACP, 0, bytes.data(), static_cast<int>(bytes.size()),
                      out.data(), size);
  return out;
}

struct LegacyCredential {
  std::wstring target;
  std::string value;
};

// Every 1.x credential "<prefix><key>", by key.
std::map<std::string, LegacyCredential> LegacyCredentials(
    const std::string& prefix) {
  std::map<std::string, LegacyCredential> result;
  const std::optional<std::wstring> wide_prefix = BytesToAnsi(prefix);
  if (!wide_prefix) return result;
  const std::wstring filter = *wide_prefix + L"*";
  DWORD count = 0;
  PCREDENTIALW* credentials = nullptr;
  if (!CredEnumerateW(filter.c_str(), 0, &count, &credentials)) {
    const DWORD error = GetLastError();
    if (error == ERROR_NOT_FOUND) return result;
    throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                     "Cannot list the flutter_secure_storage credentials",
                     error);
  }
  for (DWORD i = 0; i < count; ++i) {
    const CREDENTIALW* credential = credentials[i];
    if (credential->Type != CRED_TYPE_GENERIC || credential->TargetName == nullptr) {
      continue;
    }
    const std::wstring target(credential->TargetName);
    const std::optional<std::string> name = AnsiToBytes(target);
    if (!name || name->compare(0, prefix.size(), prefix) != 0) continue;
    const char* blob = reinterpret_cast<const char*>(credential->CredentialBlob);
    const size_t size = credential->CredentialBlobSize;
    // The plugin read the blob as a C string.
    std::string value(blob == nullptr ? "" : std::string(blob, size));
    const size_t nul = value.find('\0');
    if (nul != std::string::npos) value.resize(nul);
    result[name->substr(prefix.size())] = LegacyCredential{target, value};
  }
  CredFree(credentials);
  return result;
}

// The 2.x AES key, or nullopt when there is none.
std::optional<std::string> LegacyKey(const std::string& prefix) {
  const std::optional<std::wstring> target = BytesToAnsi("key_" + prefix);
  if (!target) return std::nullopt;
  PCREDENTIALW credential = nullptr;
  if (!CredReadW(target->c_str(), CRED_TYPE_GENERIC, 0, &credential)) {
    const DWORD error = GetLastError();
    if (error == ERROR_NOT_FOUND) return std::nullopt;
    throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                     "Cannot read the flutter_secure_storage key", error);
  }
  std::optional<std::string> key;
  if (credential->CredentialBlobSize == kLegacyKeyBytes) {
    key = std::string(reinterpret_cast<const char*>(credential->CredentialBlob),
                      kLegacyKeyBytes);
  }
  SecureZeroMemory(credential->CredentialBlob, credential->CredentialBlobSize);
  CredFree(credential);
  return key;
}

struct LegacyFile {
  std::wstring path;
  std::string key;
};

// Every 2.x ".secure" file of `prefix` in `directories`, by key; the first
// directory wins.
std::map<std::string, LegacyFile> LegacyFiles(
    const std::vector<std::wstring>& directories, const std::string& prefix) {
  std::map<std::string, LegacyFile> result;
  for (const auto& directory : directories) {
    WIN32_FIND_DATAW found{};
    HANDLE search = FindFirstFileW(Join(directory, L"*.secure").c_str(), &found);
    if (search == INVALID_HANDLE_VALUE) continue;
    do {
      if (found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
      const std::optional<std::string> name =
          internal::LegacyKeyOfFileName(found.cFileName);
      if (!name || name->compare(0, prefix.size(), prefix) != 0) continue;
      const std::string key = name->substr(prefix.size());
      if (result.count(key) == 0) {
        result[key] = LegacyFile{Join(directory, found.cFileName), key};
      }
    } while (FindNextFileW(search, &found));
    FindClose(search);
  }
  return result;
}

std::vector<std::wstring> LegacyDirectories(const Source& source) {
  std::vector<std::wstring> directories{source.directory};
  for (const auto& directory : source.legacy_directories) {
    bool seen = false;
    for (const auto& other : directories) seen = seen || SameDirectory(other, directory);
    if (!seen) directories.push_back(directory);
  }
  return directories;
}

VaultError Corrupted(const std::string& message) {
  return MakeError(error_code::kDataCorrupted, message);
}

}  // namespace

// ---- Paths -----------------------------------------------------------------

std::wstring PathProviderSupportDirectory() {
  const std::vector<BYTE> info = VersionInfo();
  std::optional<std::wstring> company;
  std::optional<std::wstring> product;
  if (auto raw = VersionValue(info, L"CompanyName")) {
    company = internal::SanitizePathProviderName(*raw);
  }
  if (auto raw = VersionValue(info, L"ProductName")) {
    product = internal::SanitizePathProviderName(*raw);
  }
  const std::wstring name = product.value_or(ExecutableBaseName());
  const std::wstring relative = company ? *company + L"\\" + name : name;
  return Join(RoamingAppData(), relative);
}

std::wstring NativeSupportDirectory() {
  const std::vector<BYTE> info = VersionInfo();
  std::wstring company = L"placeholder_company";
  std::wstring product = L"placeholder_product";
  if (!info.empty()) {
    if (auto raw = VersionValue(info, L"CompanyName")) company = SanitizeNativeName(*raw);
    if (auto raw = VersionValue(info, L"ProductName")) product = SanitizeNativeName(*raw);
  }
  return Join(RoamingAppData(), company + L"\\" + product);
}

std::string DefaultLegacyPrefix() {
  const std::optional<std::string> name = AnsiToBytes(ExecutableBaseName());
  return name ? *name + kLegacyPrefixSuffix : std::string();
}

Source MakeSource(const std::optional<std::wstring>& directory,
                  const std::optional<std::string>& legacy_prefix) {
  Source source;
  if (directory) {
    source.directory = *directory;
  } else {
    source.directory = PathProviderSupportDirectory();
    source.legacy_directories.push_back(NativeSupportDirectory());
  }
  source.legacy_prefix = legacy_prefix ? *legacy_prefix : DefaultLegacyPrefix();
  return source;
}

// ---- Read and delete -------------------------------------------------------

ReadResult Read(const Source& source) {
  ReadResult result;

  // flutter_secure_storage.dat.
  if (auto blob = ReadFileBytes(Join(source.directory, kDataFileName))) {
    if (!blob->empty()) {
      std::string json = internal::Unprotect(*blob);
      crossvault_windows::internal::ScopedWipe wipe(json);
      auto object = crossvault_fss_json::ParseObject(json);
      if (!object) {
        throw Corrupted("flutter_secure_storage.dat does not hold a JSON object.");
      }
      for (auto& [key, value] : *object) {
        if (IsUtf8(key) && IsUtf8(value)) {
          result.values[key] = value;
        } else {
          result.failures[key] = Corrupted("The value is not valid UTF-8.");
        }
      }
    }
  }
  if (source.legacy_prefix.empty()) return result;

  // 2.x ".secure" files.
  const auto files = LegacyFiles(LegacyDirectories(source), source.legacy_prefix);
  std::optional<std::string> legacy_key;
  if (!files.empty()) legacy_key = LegacyKey(source.legacy_prefix);
  for (const auto& [key, file] : files) {
    if (result.values.count(key) || result.failures.count(key)) continue;
    if (!legacy_key) {
      result.failures[key] = MakeError(
          error_code::kKeyInvalidated,
          "The flutter_secure_storage key credential is missing.");
      continue;
    }
    try {
      const auto blob = ReadFileBytes(file.path);
      if (!blob) continue;
      std::string value = internal::DecryptLegacyFile(*legacy_key, *blob);
      if (!IsUtf8(value)) throw Corrupted("The value is not valid UTF-8.");
      result.values[key] = value;
    } catch (const VaultError& error) {
      result.failures[key] = error;
    }
  }
  if (legacy_key) crossvault_windows::internal::Wipe(*legacy_key);

  // 1.x credentials.
  for (const auto& [key, credential] : LegacyCredentials(source.legacy_prefix)) {
    if (result.values.count(key) || result.failures.count(key)) continue;
    if (IsUtf8(credential.value)) {
      result.values[key] = credential.value;
    } else {
      result.failures[key] = Corrupted("The value is not valid UTF-8.");
    }
  }
  return result;
}

void Delete(const Source& source, const std::vector<std::string>& keys) {
  if (keys.empty()) return;

  const std::wstring data_path = Join(source.directory, kDataFileName);
  if (auto blob = ReadFileBytes(data_path)) {
    if (!blob->empty()) {
      std::string json = internal::Unprotect(*blob);
      crossvault_windows::internal::ScopedWipe wipe(json);
      auto object = crossvault_fss_json::ParseObject(json);
      if (!object) {
        throw Corrupted("flutter_secure_storage.dat does not hold a JSON object.");
      }
      size_t removed = 0;
      for (const auto& key : keys) removed += object->erase(key);
      if (removed > 0) {
        if (object->empty()) {
          RemoveFile(data_path);
        } else {
          std::string updated = crossvault_fss_json::SerializeObject(*object);
          crossvault_windows::internal::ScopedWipe wipe_updated(updated);
          WriteFileAtomically(data_path, internal::Protect(updated));
        }
      }
    }
  }
  if (source.legacy_prefix.empty()) return;

  const std::set<std::string> wanted(keys.begin(), keys.end());
  for (const auto& directory : LegacyDirectories(source)) {
    for (const auto& [key, file] : LegacyFiles({directory}, source.legacy_prefix)) {
      if (wanted.count(key)) RemoveFile(file.path);
    }
  }
  for (const auto& [key, credential] : LegacyCredentials(source.legacy_prefix)) {
    if (!wanted.count(key)) continue;
    if (!CredDeleteW(credential.target.c_str(), CRED_TYPE_GENERIC, 0)) {
      const DWORD error = GetLastError();
      if (error != ERROR_NOT_FOUND) {
        throw Win32Error(crossvault_windows::internal::CodeForWin32(error),
                         "Cannot delete a flutter_secure_storage credential",
                         error);
      }
    }
  }
}

// ---- Internal --------------------------------------------------------------

namespace internal {

std::optional<std::wstring> SanitizePathProviderName(const std::wstring& raw) {
  std::wstring text = raw;
  for (auto& c : text) {
    if (wcschr(L"<>:\"/\\|?*", c) != nullptr && c != L'\0') c = L'_';
  }
  // Dart's trimRight(), then the removal of trailing dots.
  while (!text.empty() && std::iswspace(text.back())) text.pop_back();
  while (!text.empty() && text.back() == L'.') text.pop_back();
  if (text.size() > 255) text.resize(255);
  if (text.empty()) return std::nullopt;
  return text;
}

std::wstring LegacyFileName(const std::string& prefixed_key) {
  std::wstring name;
  for (const char c : prefixed_key) name.push_back(static_cast<wchar_t>(c));
  return name + kLegacyExtension;
}

std::optional<std::string> LegacyKeyOfFileName(const std::wstring& file_name) {
  const size_t extension = wcslen(kLegacyExtension);
  if (file_name.size() <= extension ||
      file_name.compare(file_name.size() - extension, extension,
                        kLegacyExtension) != 0) {
    return std::nullopt;
  }
  std::string key;
  for (size_t i = 0; i < file_name.size() - extension; ++i) {
    const wchar_t c = file_name[i];
    if (c < 0x80) {
      key.push_back(static_cast<char>(c));
    } else if (c >= 0xFF80) {
      key.push_back(static_cast<char>(c & 0xFF));
    } else {
      return std::nullopt;
    }
  }
  return key;
}

std::string DecryptLegacyFile(const std::string& key, const std::string& blob) {
  if (blob.size() <= kNonceBytes + kTagBytes) {
    throw Corrupted("The flutter_secure_storage file is too short.");
  }
  std::string plain = crossvault_windows::internal::AesGcmDecrypt(
      key, blob.substr(0, kNonceBytes), std::string(),
      blob.substr(kNonceBytes + kTagBytes), blob.substr(kNonceBytes, kTagBytes));
  // The plugin encrypted the value with its terminating NUL and read it
  // back as a C string.
  const size_t nul = plain.find('\0');
  if (nul != std::string::npos) plain.resize(nul);
  return plain;
}

std::string EncryptLegacyFile(const std::string& key, const std::string& value) {
  std::string nonce(kNonceBytes, '\0');
  crossvault_windows::internal::RandomBytes(nonce.data(), nonce.size());
  std::string tag;
  const std::string cipher = crossvault_windows::internal::AesGcmEncrypt(
      key, nonce, std::string(), value + std::string(1, '\0'), &tag);
  return nonce + tag + cipher;
}

std::string Protect(const std::string& plain) {
  DATA_BLOB in{static_cast<DWORD>(plain.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(plain.data()))};
  DATA_BLOB out{};
  if (!CryptProtectData(&in, nullptr, nullptr, nullptr, nullptr,
                        CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    const DWORD error = GetLastError();
    throw Win32Error(error_code::kUnknown, "CryptProtectData failed", error);
  }
  std::string blob(reinterpret_cast<const char*>(out.pbData), out.cbData);
  LocalFree(out.pbData);
  return blob;
}

std::string Unprotect(const std::string& blob) {
  DATA_BLOB in{static_cast<DWORD>(blob.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(blob.data()))};
  DATA_BLOB out{};
  if (!CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    const DWORD error = GetLastError();
    throw Win32Error(crossvault_windows::internal::CodeForUnprotect(error),
                     "Cannot decrypt flutter_secure_storage.dat", error);
  }
  std::string plain(reinterpret_cast<const char*>(out.pbData), out.cbData);
  SecureZeroMemory(out.pbData, out.cbData);
  LocalFree(out.pbData);
  return plain;
}

}  // namespace internal

}  // namespace fss
}  // namespace crossvault_windows
