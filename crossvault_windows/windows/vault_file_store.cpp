// The DPAPI file store: one protected envelope per file.

#include <windows.h>

#include <optional>
#include <string>
#include <vector>

#include "vault_internal.h"

namespace crossvault_windows {
namespace internal {

namespace {

// Files larger than this are not crossvault items.
constexpr ULONGLONG kMaxFileBytes = 2ull * kMaxValueBytes + 64 * 1024;

class Handle {
 public:
  explicit Handle(HANDLE handle) : handle_(handle) {}
  ~Handle() {
    if (handle_ != INVALID_HANDLE_VALUE) CloseHandle(handle_);
  }
  Handle(const Handle&) = delete;
  Handle& operator=(const Handle&) = delete;
  HANDLE get() const { return handle_; }
  bool valid() const { return handle_ != INVALID_HANDLE_VALUE; }
  void Close() {
    if (handle_ != INVALID_HANDLE_VALUE) CloseHandle(handle_);
    handle_ = INVALID_HANDLE_VALUE;
  }

 private:
  HANDLE handle_;
};

bool IsNotFound(DWORD error) {
  return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
}

// Antivirus and indexers open new files for a moment; retry briefly.
bool IsTransient(DWORD error) {
  return error == ERROR_ACCESS_DENIED || error == ERROR_SHARING_VIOLATION ||
         error == ERROR_LOCK_VIOLATION;
}

std::optional<std::string> ReadWholeFile(const std::wstring& path) {
  HANDLE raw = INVALID_HANDLE_VALUE;
  for (int attempt = 0;; ++attempt) {
    raw = CreateFileW(path.c_str(), GENERIC_READ,
                      FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
                      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (raw != INVALID_HANDLE_VALUE) break;
    const DWORD error = GetLastError();
    if (IsNotFound(error)) return std::nullopt;
    if (!IsTransient(error) || attempt >= 5) {
      throw Win32Error(CodeForWin32(error), "Cannot open the item file", error);
    }
    Sleep(20);
  }
  Handle file(raw);
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(file.get(), &size)) {
    const DWORD error = GetLastError();
    throw Win32Error(CodeForWin32(error), "Cannot read the item file", error);
  }
  if (static_cast<ULONGLONG>(size.QuadPart) > kMaxFileBytes) {
    throw MakeError(error_code::kDataCorrupted,
                    "The item file is larger than any crossvault item.");
  }
  std::string data(static_cast<size_t>(size.QuadPart), '\0');
  size_t offset = 0;
  while (offset < data.size()) {
    const DWORD chunk = static_cast<DWORD>(
        (data.size() - offset) > (1u << 30) ? (1u << 30) : (data.size() - offset));
    DWORD read = 0;
    if (!ReadFile(file.get(), data.data() + offset, chunk, &read, nullptr)) {
      const DWORD error = GetLastError();
      throw Win32Error(CodeForWin32(error), "Cannot read the item file", error);
    }
    if (read == 0) break;
    offset += read;
  }
  data.resize(offset);
  return data;
}

void WriteFileAtomically(const std::wstring& path, const std::string& data) {
  const std::wstring temp = path + L".tmp";
  {
    Handle file(CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS,
                            FILE_ATTRIBUTE_NORMAL |
                                FILE_ATTRIBUTE_NOT_CONTENT_INDEXED,
                            nullptr));
    if (!file.valid()) {
      const DWORD error = GetLastError();
      throw Win32Error(CodeForWin32(error), "Cannot create the item file",
                       error);
    }
    size_t offset = 0;
    while (offset < data.size()) {
      const DWORD chunk = static_cast<DWORD>(
          (data.size() - offset) > (1u << 30) ? (1u << 30)
                                              : (data.size() - offset));
      DWORD written = 0;
      if (!WriteFile(file.get(), data.data() + offset, chunk, &written,
                     nullptr)) {
        const DWORD error = GetLastError();
        file.Close();
        DeleteFileW(temp.c_str());
        throw Win32Error(CodeForWin32(error), "Cannot write the item file",
                         error);
      }
      offset += written;
    }
    if (!FlushFileBuffers(file.get())) {
      const DWORD error = GetLastError();
      file.Close();
      DeleteFileW(temp.c_str());
      throw Win32Error(CodeForWin32(error), "Cannot flush the item file",
                       error);
    }
  }
  for (int attempt = 0;; ++attempt) {
    if (MoveFileExW(temp.c_str(), path.c_str(),
                    MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
      return;
    }
    const DWORD error = GetLastError();
    if (!IsTransient(error) || attempt >= 10) {
      DeleteFileW(temp.c_str());
      throw Win32Error(CodeForWin32(error), "Cannot replace the item file",
                       error);
    }
    Sleep(20);
  }
}

void DeleteFileIfExists(const std::wstring& path) {
  for (int attempt = 0;; ++attempt) {
    if (DeleteFileW(path.c_str())) return;
    const DWORD error = GetLastError();
    if (IsNotFound(error)) return;
    if (!IsTransient(error) || attempt >= 10) {
      throw Win32Error(CodeForWin32(error), "Cannot delete the item file",
                       error);
    }
    Sleep(20);
  }
}

bool IsItemFileName(const std::wstring& name) {
  if (name.size() != 64 + 5 || name.compare(64, 5, L".cvlt") != 0) {
    return false;
  }
  for (size_t i = 0; i < 64; ++i) {
    const wchar_t c = name[i];
    if (!((c >= L'0' && c <= L'9') || (c >= L'a' && c <= L'f'))) return false;
  }
  return true;
}

template <typename Callback>
void ForEachFile(const std::wstring& directory, const wchar_t* pattern,
                 Callback callback) {
  WIN32_FIND_DATAW data;
  const std::wstring query = directory + L"\\" + pattern;
  HANDLE find = FindFirstFileExW(query.c_str(), FindExInfoBasic, &data,
                                 FindExSearchNameMatch, nullptr, 0);
  if (find == INVALID_HANDLE_VALUE) {
    const DWORD error = GetLastError();
    if (IsNotFound(error) || error == ERROR_NO_MORE_FILES) return;
    throw Win32Error(CodeForWin32(error), "Cannot list the store", error);
  }
  std::vector<std::wstring> names;
  do {
    if ((data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
      names.emplace_back(data.cFileName);
    }
  } while (FindNextFileW(find, &data));
  const DWORD error = GetLastError();
  FindClose(find);
  if (error != ERROR_NO_MORE_FILES) {
    throw Win32Error(CodeForWin32(error), "Cannot list the store", error);
  }
  for (const auto& name : names) callback(name);
}

}  // namespace

FileStore::FileStore(std::wstring directory, std::string entropy)
    : directory_(std::move(directory)), entropy_(std::move(entropy)) {}

std::wstring FileStore::PathOf(const std::wstring& file_name) const {
  return directory_ + L"\\" + file_name;
}

Envelope FileStore::Decrypt(const std::string& blob) const {
  std::string plain = DpapiUnprotect(blob, entropy_);
  Envelope envelope;
  // Wipe the plaintext whatever DecodeEnvelope does.
  ScopedWipe wipe_plain(plain);
  envelope = DecodeEnvelope(plain);
  return envelope;
}

bool FileStore::Exists(const std::string& key) const {
  const std::wstring path = PathOf(ItemFileName(key));
  const DWORD attributes = GetFileAttributesW(path.c_str());
  if (attributes != INVALID_FILE_ATTRIBUTES) return true;
  const DWORD error = GetLastError();
  if (IsNotFound(error)) return false;
  throw Win32Error(CodeForWin32(error), "Cannot check the item file", error);
}

std::optional<Envelope> FileStore::Read(const std::string& key) const {
  const std::optional<std::string> blob = ReadWholeFile(PathOf(ItemFileName(key)));
  if (!blob) return std::nullopt;
  Envelope envelope = Decrypt(*blob);
  if (envelope.key != key) {
    throw MakeError(error_code::kDataCorrupted,
                    "The item file holds another key.");
  }
  return envelope;
}

void FileStore::Write(const Envelope& envelope) const {
  std::string plain = EncodeEnvelope(envelope);
  std::string blob;
  ScopedWipe wipe_plain(plain);
  blob = DpapiProtect(plain, entropy_);
  WriteFileAtomically(PathOf(ItemFileName(envelope.key)), blob);
}

void FileStore::Remove(const std::string& key) const {
  DeleteFileIfExists(PathOf(ItemFileName(key)));
}

std::vector<FileStore::Item> FileStore::List() const {
  std::vector<Item> items;
  ForEachFile(directory_, L"*.cvlt", [&](const std::wstring& name) {
    if (!IsItemFileName(name)) return;
    Item item;
    item.file_name = name;
    try {
      const std::optional<std::string> blob = ReadWholeFile(PathOf(name));
      if (!blob) return;  // deleted meanwhile by a non-crossvault process
      Envelope envelope = Decrypt(*blob);
      if (ItemFileName(envelope.key) != name) {
        throw MakeError(error_code::kDataCorrupted,
                        "The item file holds another key.");
      }
      item.envelope = std::move(envelope);
    } catch (const VaultError& error) {
      item.error = error;
    }
    items.push_back(std::move(item));
  });
  return items;
}

void FileStore::RemoveFile(const std::wstring& file_name) const {
  DeleteFileIfExists(PathOf(file_name));
}

void FileStore::RemoveTemporaryFiles() const {
  ForEachFile(directory_, L"*.tmp", [&](const std::wstring& name) {
    DeleteFileIfExists(PathOf(name));
  });
}

}  // namespace internal
}  // namespace crossvault_windows
