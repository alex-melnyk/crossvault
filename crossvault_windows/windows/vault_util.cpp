// Errors, encodings, hashing, DPAPI, paths and locks.

#include <windows.h>
#include <bcrypt.h>
#include <dpapi.h>
#include <shlobj.h>

#include <climits>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "vault_internal.h"

namespace crossvault_windows {
namespace internal {

namespace {

std::string SystemMessage(int64_t status) {
  wchar_t* buffer = nullptr;
  const DWORD length = FormatMessageW(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
          FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr, static_cast<DWORD>(status), 0,
      reinterpret_cast<wchar_t*>(&buffer), 0, nullptr);
  if (length == 0 || buffer == nullptr) return std::string();
  std::wstring text(buffer, length);
  LocalFree(buffer);
  while (!text.empty() && (text.back() == L'\r' || text.back() == L'\n' ||
                           text.back() == L' ' || text.back() == L'.')) {
    text.pop_back();
  }
  // Never throws: a message with bad characters is dropped.
  const int size = WideCharToMultiByte(CP_UTF8, 0, text.data(),
                                       static_cast<int>(text.size()), nullptr,
                                       0, nullptr, nullptr);
  if (size <= 0) return std::string();
  std::string utf8(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      utf8.data(), size, nullptr, nullptr);
  return utf8;
}

std::string Hex32(int64_t status) {
  char buffer[16];
  sprintf_s(buffer, "0x%08X", static_cast<unsigned int>(status));
  return buffer;
}

}  // namespace

VaultError MakeError(const char* code, const std::string& message) {
  VaultError error;
  error.code = code;
  error.message = message;
  return error;
}

VaultError StatusError(const char* code, const std::string& what,
                       int64_t status, const char* type) {
  VaultError error;
  error.code = code;
  const std::string text = SystemMessage(status);
  error.message = what + " (" + Hex32(status) + (text.empty() ? "" : ": ") +
                  text + ").";
  error.native_status = status;
  error.native_type = type;
  return error;
}

VaultError Win32Error(const char* code, const std::string& what, DWORD error) {
  return StatusError(code, what, static_cast<int64_t>(error),
                     native_type::kWin32);
}

const char* CodeForWin32(DWORD error) {
  switch (error) {
    case ERROR_DISK_FULL:
    case ERROR_HANDLE_DISK_FULL:
    case ERROR_DISK_QUOTA_EXCEEDED:
      return error_code::kStorageFull;
    case ERROR_ACCESS_DENIED:
    case ERROR_SHARING_VIOLATION:
    case ERROR_LOCK_VIOLATION:
    case ERROR_NO_SUCH_LOGON_SESSION:
    case ERROR_NOT_READY:
    case ERROR_TIMEOUT:
      return error_code::kKeystoreUnavailable;
    case ERROR_INVALID_NAME:
    case ERROR_BAD_PATHNAME:
    case ERROR_FILENAME_EXCED_RANGE:
    case ERROR_DIRECTORY:
      return error_code::kInvalidArgument;
    default:
      return error_code::kUnknown;
  }
}

const char* CodeForUnprotect(DWORD error) {
  switch (static_cast<HRESULT>(error)) {
    case static_cast<HRESULT>(ERROR_INVALID_DATA):
    case static_cast<HRESULT>(ERROR_INVALID_PARAMETER):
    case NTE_BAD_DATA:
    case NTE_BAD_LEN:
    case NTE_BAD_SIGNATURE:
    case CRYPT_E_BAD_ENCODE:
    case CRYPT_E_ASN1_BADTAG:
      return error_code::kDataCorrupted;
    case NTE_BAD_KEY_STATE:
    case NTE_BAD_KEYSET:
    case NTE_NO_KEY:
    case NTE_BAD_KEY:
      return error_code::kKeyInvalidated;
    default:
      return error_code::kKeystoreUnavailable;
  }
}

const char* CodeForNcrypt(SECURITY_STATUS status, bool using_key) {
  switch (status) {
    case NTE_BAD_KEYSET:
    case NTE_NO_KEY:
    case NTE_BAD_KEY:
    case NTE_BAD_KEY_STATE:
    case TPM_E_PCP_AUTHENTICATION_FAILED:
      return using_key ? error_code::kKeyInvalidated
                       : error_code::kKeystoreUnavailable;
    case NTE_BAD_DATA:
    case NTE_BAD_LEN:
    case NTE_INVALID_PARAMETER:
      return using_key ? error_code::kDataCorrupted
                       : error_code::kKeystoreUnavailable;
    default:
      // Includes NTE_DEVICE_NOT_FOUND, NTE_DEVICE_NOT_READY, TBS_E_* and
      // TPM_E_*: the TPM is missing, busy or failing; nothing was changed.
      return error_code::kKeystoreUnavailable;
  }
}

std::wstring Utf8ToWide(const std::string& utf8, const char* code_on_error) {
  if (utf8.empty()) return std::wstring();
  if (utf8.size() > static_cast<size_t>(INT_MAX)) {
    throw MakeError(error_code::kValueTooLarge, "String is too long.");
  }
  const int size =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                          static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) {
    throw Win32Error(code_on_error, "Invalid UTF-8", GetLastError());
  }
  std::wstring wide(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                      static_cast<int>(utf8.size()), wide.data(), size);
  return wide;
}

std::string WideToUtf8(const std::wstring& wide, const char* code_on_error) {
  if (wide.empty()) return std::string();
  if (wide.size() > static_cast<size_t>(INT_MAX)) {
    throw MakeError(error_code::kValueTooLarge, "String is too long.");
  }
  const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                                       wide.data(), static_cast<int>(wide.size()),
                                       nullptr, 0, nullptr, nullptr);
  if (size <= 0) {
    throw Win32Error(code_on_error, "Invalid UTF-16", GetLastError());
  }
  std::string utf8(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide.data(),
                      static_cast<int>(wide.size()), utf8.data(), size, nullptr,
                      nullptr);
  return utf8;
}

std::string Sha256(const std::string& data) {
  std::string digest(32, '\0');
  const NTSTATUS status = BCryptHash(
      BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
      reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())),
      static_cast<ULONG>(data.size()), reinterpret_cast<PUCHAR>(digest.data()),
      static_cast<ULONG>(digest.size()));
  if (!BCRYPT_SUCCESS(status)) {
    throw StatusError(error_code::kUnknown, "SHA-256 failed", status,
                      native_type::kNtStatus);
  }
  return digest;
}

std::string Sha256Hex(const std::string& data) {
  unsigned char digest[32];
  const NTSTATUS status = BCryptHash(
      BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
      reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())),
      static_cast<ULONG>(data.size()), digest, sizeof(digest));
  if (!BCRYPT_SUCCESS(status)) {
    throw StatusError(error_code::kUnknown, "SHA-256 failed", status,
                      native_type::kNtStatus);
  }
  static const char kHex[] = "0123456789abcdef";
  std::string hex;
  hex.reserve(64);
  for (unsigned char byte : digest) {
    hex.push_back(kHex[byte >> 4]);
    hex.push_back(kHex[byte & 0x0F]);
  }
  return hex;
}

void RandomBytes(void* buffer, size_t size) {
  const NTSTATUS status =
      BCryptGenRandom(nullptr, static_cast<PUCHAR>(buffer),
                      static_cast<ULONG>(size), BCRYPT_USE_SYSTEM_PREFERRED_RNG);
  if (!BCRYPT_SUCCESS(status)) {
    throw StatusError(error_code::kKeystoreUnavailable, "BCryptGenRandom failed",
                      status, native_type::kNtStatus);
  }
}

void Wipe(std::string& secret) {
  if (!secret.empty()) SecureZeroMemory(secret.data(), secret.size());
  secret.clear();
}

// ---- Envelope --------------------------------------------------------------

std::string EncodeEnvelope(const Envelope& envelope) {
  const uint32_t key_length = static_cast<uint32_t>(envelope.key.size());
  std::string bytes;
  bytes.reserve(10 + envelope.key.size() + envelope.payload.size());
  bytes.append("CVLT", 4);
  bytes.push_back(static_cast<char>(kEnvelopeVersion));
  bytes.push_back(static_cast<char>((envelope.tpm_wrapped ? kFlagTpmWrapped : 0) |
                                   (envelope.hello_wrapped ? kFlagHelloWrapped : 0)));
  for (int i = 0; i < 4; ++i) {
    bytes.push_back(static_cast<char>((key_length >> (8 * i)) & 0xFF));
  }
  bytes.append(envelope.key);
  bytes.append(envelope.payload);
  return bytes;
}

Envelope DecodeEnvelope(const std::string& bytes) {
  if (bytes.size() < 10 || bytes.compare(0, 4, "CVLT") != 0) {
    throw MakeError(error_code::kDataCorrupted,
                    "Stored item is not a crossvault envelope.");
  }
  const unsigned char version = static_cast<unsigned char>(bytes[4]);
  if (version != kEnvelopeVersion) {
    throw MakeError(error_code::kUnsupported,
                    "Stored item has format version " +
                        std::to_string(version) +
                        "; it was written by a newer crossvault.");
  }
  const unsigned char flags = static_cast<unsigned char>(bytes[5]);
  if ((flags & ~(kFlagTpmWrapped | kFlagHelloWrapped)) != 0) {
    throw MakeError(error_code::kDataCorrupted,
                    "Stored item has unknown flags.");
  }
  uint32_t key_length = 0;
  for (int i = 0; i < 4; ++i) {
    key_length |= static_cast<uint32_t>(static_cast<unsigned char>(bytes[6 + i]))
                  << (8 * i);
  }
  if (key_length == 0 || key_length > bytes.size() - 10) {
    throw MakeError(error_code::kDataCorrupted,
                    "Stored item has an invalid key length.");
  }
  Envelope envelope;
  envelope.tpm_wrapped = (flags & kFlagTpmWrapped) != 0;
  envelope.hello_wrapped = (flags & kFlagHelloWrapped) != 0;
  envelope.key = bytes.substr(10, key_length);
  envelope.payload = bytes.substr(10 + key_length);
  return envelope;
}

// ---- DPAPI -----------------------------------------------------------------

std::string DpapiProtect(const std::string& plain, const std::string& entropy) {
  DATA_BLOB in{static_cast<DWORD>(plain.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(plain.data()))};
  DATA_BLOB salt{static_cast<DWORD>(entropy.size()),
                 reinterpret_cast<BYTE*>(const_cast<char*>(entropy.data()))};
  DATA_BLOB out{};
  if (!CryptProtectData(&in, nullptr, &salt, nullptr, nullptr,
                        CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    const DWORD error = GetLastError();
    throw Win32Error(error == ERROR_NOT_ENOUGH_MEMORY || error == ERROR_OUTOFMEMORY
                         ? error_code::kUnknown
                         : error_code::kKeystoreUnavailable,
                     "CryptProtectData failed", error);
  }
  std::string blob(reinterpret_cast<const char*>(out.pbData), out.cbData);
  LocalFree(out.pbData);
  return blob;
}

std::string DpapiUnprotect(const std::string& blob, const std::string& entropy) {
  DATA_BLOB in{static_cast<DWORD>(blob.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(blob.data()))};
  DATA_BLOB salt{static_cast<DWORD>(entropy.size()),
                 reinterpret_cast<BYTE*>(const_cast<char*>(entropy.data()))};
  DATA_BLOB out{};
  if (!CryptUnprotectData(&in, nullptr, &salt, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    const DWORD error = GetLastError();
    throw Win32Error(CodeForUnprotect(error), "CryptUnprotectData failed",
                     error);
  }
  std::string plain(reinterpret_cast<const char*>(out.pbData), out.cbData);
  SecureZeroMemory(out.pbData, out.cbData);
  LocalFree(out.pbData);
  return plain;
}

// ---- Locks -----------------------------------------------------------------

namespace {

std::mutex& ProcessMutex(std::wstring id) {
  static std::mutex registry_mutex;
  // Leaked on purpose: plugin instances may outlive static destruction.
  static auto* registry = new std::map<std::wstring, std::unique_ptr<std::mutex>>();
  if (!id.empty()) {
    CharLowerBuffW(id.data(), static_cast<DWORD>(id.size()));
  }
  std::lock_guard<std::mutex> guard(registry_mutex);
  auto& entry = (*registry)[id];
  if (!entry) entry = std::make_unique<std::mutex>();
  return *entry;
}

void CreateDirectories(const std::wstring& directory) {
  const int result = SHCreateDirectoryExW(nullptr, directory.c_str(), nullptr);
  if (result != ERROR_SUCCESS && result != ERROR_ALREADY_EXISTS &&
      result != ERROR_FILE_EXISTS) {
    throw Win32Error(CodeForWin32(static_cast<DWORD>(result)),
                     "Cannot create the store directory",
                     static_cast<DWORD>(result));
  }
  const DWORD attributes = GetFileAttributesW(directory.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
    throw MakeError(error_code::kInvalidArgument,
                    "The store path exists and is not a directory.");
  }
}

}  // namespace

StoreLock::StoreLock(const std::wstring& directory)
    : process_lock_(ProcessMutex(L"file:" + directory)) {
  CreateDirectories(directory);
  const std::wstring path = directory + L"\\.lock";
  file_ = CreateFileW(path.c_str(), GENERIC_READ | GENERIC_WRITE,
                      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                      nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_HIDDEN, nullptr);
  if (file_ == INVALID_HANDLE_VALUE) {
    const DWORD error = GetLastError();
    throw Win32Error(CodeForWin32(error), "Cannot open the store lock file",
                     error);
  }
  const ULONGLONG deadline = GetTickCount64() + kLockTimeoutMs;
  DWORD wait = 1;
  for (;;) {
    OVERLAPPED overlapped{};
    if (LockFileEx(file_, LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY,
                   0, 1, 0, &overlapped)) {
      return;
    }
    const DWORD error = GetLastError();
    if (error != ERROR_LOCK_VIOLATION && error != ERROR_IO_PENDING) {
      CloseHandle(file_);
      throw Win32Error(CodeForWin32(error), "Cannot lock the store", error);
    }
    if (GetTickCount64() >= deadline) {
      CloseHandle(file_);
      throw Win32Error(error_code::kKeystoreUnavailable,
                       "Another process holds the store lock", ERROR_TIMEOUT);
    }
    Sleep(wait);
    if (wait < 50) wait *= 2;
  }
}

StoreLock::~StoreLock() {
  OVERLAPPED overlapped{};
  UnlockFileEx(file_, 0, 1, 0, &overlapped);
  CloseHandle(file_);
}

CredentialLock::CredentialLock(const std::string& name_space)
    : process_lock_(ProcessMutex(L"cred:" + Utf8ToWide(name_space))) {
  const std::wstring name = L"Local\\crossvault.credentials." + Utf8ToWide(name_space);
  mutex_ = CreateMutexW(nullptr, FALSE, name.c_str());
  if (mutex_ == nullptr) {
    const DWORD error = GetLastError();
    throw Win32Error(CodeForWin32(error), "Cannot create the store mutex",
                     error);
  }
  const DWORD result = WaitForSingleObject(mutex_, kLockTimeoutMs);
  if (result != WAIT_OBJECT_0 && result != WAIT_ABANDONED) {
    CloseHandle(mutex_);
    throw Win32Error(error_code::kKeystoreUnavailable,
                     "Another process holds the store lock",
                     result == WAIT_TIMEOUT ? ERROR_TIMEOUT : GetLastError());
  }
}

CredentialLock::~CredentialLock() {
  ReleaseMutex(mutex_);
  CloseHandle(mutex_);
}

}  // namespace internal

// ---- Paths -------------------------------------------------------------------

namespace {

using internal::MakeError;

// Makes a version-resource string usable as one path component.
std::wstring PathComponent(std::wstring text) {
  std::wstring clean;
  for (wchar_t c : text) {
    if (c < 0x20 || wcschr(L"<>:\"/\\|?*", c) != nullptr) continue;
    clean.push_back(c);
  }
  while (!clean.empty() && (clean.back() == L' ' || clean.back() == L'.')) {
    clean.pop_back();
  }
  while (!clean.empty() && clean.front() == L' ') clean.erase(0, 1);
  return clean;
}

std::wstring ExecutablePath() {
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

std::wstring VersionString(const std::vector<BYTE>& data, const wchar_t* name) {
  struct Translation {
    WORD language;
    WORD code_page;
  };
  std::vector<std::wstring> blocks;
  Translation* translations = nullptr;
  UINT size = 0;
  if (VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation",
                     reinterpret_cast<void**>(&translations), &size)) {
    for (UINT i = 0; i < size / sizeof(Translation); ++i) {
      wchar_t block[64];
      swprintf_s(block, L"\\StringFileInfo\\%04x%04x\\", static_cast<unsigned>(translations[i].language),
                 static_cast<unsigned>(translations[i].code_page));
      blocks.emplace_back(block);
    }
  }
  blocks.emplace_back(L"\\StringFileInfo\\040904b0\\");
  blocks.emplace_back(L"\\StringFileInfo\\040904e4\\");
  for (const auto& block : blocks) {
    wchar_t* value = nullptr;
    UINT length = 0;
    const std::wstring query = block + name;
    if (VerQueryValueW(data.data(), query.c_str(),
                       reinterpret_cast<void**>(&value), &length) &&
        value != nullptr && length > 0) {
      std::wstring clean = PathComponent(std::wstring(value, wcsnlen(value, length)));
      if (!clean.empty()) return clean;
    }
  }
  return std::wstring();
}

std::wstring ComputeAppId() {
  const std::wstring exe = ExecutablePath();
  DWORD handle = 0;
  const DWORD size = GetFileVersionInfoSizeW(exe.c_str(), &handle);
  if (size > 0) {
    std::vector<BYTE> data(size);
    if (GetFileVersionInfoW(exe.c_str(), 0, size, data.data())) {
      const std::wstring company = VersionString(data, L"CompanyName");
      const std::wstring product = VersionString(data, L"ProductName");
      if (!company.empty() && !product.empty()) {
        return company + L"\\" + product;
      }
    }
  }
  std::wstring name = exe.substr(exe.find_last_of(L"\\/") + 1);
  const size_t dot = name.find_last_of(L'.');
  if (dot != std::wstring::npos && dot > 0) name.resize(dot);
  name = PathComponent(name);
  return name.empty() ? L"crossvault_app" : name;
}

std::wstring LocalAppData() {
  PWSTR path = nullptr;
  const HRESULT result =
      SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DEFAULT, nullptr, &path);
  if (FAILED(result) || path == nullptr) {
    if (path != nullptr) CoTaskMemFree(path);
    throw internal::StatusError(error_code::kKeystoreUnavailable,
                                "Cannot find %LOCALAPPDATA%", result,
                                native_type::kHresult);
  }
  std::wstring local(path);
  CoTaskMemFree(path);
  return local;
}

}  // namespace

std::wstring AppId() {
  static std::once_flag once;
  static std::wstring* app_id = nullptr;
  std::call_once(once, [] { app_id = new std::wstring(ComputeAppId()); });
  return *app_id;
}

std::wstring StoreDirectory(const StoreOptions& options) {
  std::wstring base = options.storage_directory;
  if (base.empty()) {
    const std::wstring app_id = options.app_id.empty() ? AppId() : options.app_id;
    base = LocalAppData() + L"\\" + app_id + L"\\crossvault";
  }
  while (base.size() > 3 && (base.back() == L'\\' || base.back() == L'/')) {
    base.pop_back();
  }
  return base + L"\\" + internal::Utf8ToWide(options.name_space);
}

std::wstring ItemFileName(const std::string& key) {
  return internal::Utf8ToWide(internal::Sha256Hex(key)) + L".cvlt";
}

std::string StoreEntropy(const StoreOptions& options) {
  return "crossvault:" + options.name_space;
}

std::wstring TpmKeyName(const StoreOptions& options) {
  const std::wstring app_id = options.app_id.empty() ? AppId() : options.app_id;
  return L"crossvault:" + app_id + L":" + internal::Utf8ToWide(options.name_space);
}

std::vector<std::wstring> LegacyTargetPrefixes(const std::string& name_space) {
  std::vector<std::wstring> prefixes{internal::Utf8ToWide(name_space) + L":"};
  if (name_space == "crossvault") {
    prefixes.emplace_back(L"io.alexmelnyk.crossvault:");
  }
  return prefixes;
}

}  // namespace crossvault_windows
