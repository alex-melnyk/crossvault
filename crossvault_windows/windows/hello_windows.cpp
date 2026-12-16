// Windows Hello through KeyCredentialManager (C++/WinRT).
//
// Each store has one Hello key, "crossvault:<app id>:<namespace>". Unlocking
// it signs a fixed challenge (RSA PKCS#1 v1.5, so the signature is the same
// every time); SHA-256 of the signature is the AES key of the store's
// protected values. Nothing derived from it is stored. A Hello reset
// deletes the key, and the values sealed with it read as keyInvalidated.

#include "hello_windows.h"

#include <windows.h>

#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.h>
#include <winrt/Windows.Security.Cryptography.h>
#include <winrt/Windows.Storage.Streams.h>

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>

#include "vault_internal.h"

namespace crossvault_windows {

namespace {

using internal::MakeError;
using winrt::Windows::Security::Credentials::KeyCredential;
using winrt::Windows::Security::Credentials::KeyCredentialCreationOption;
using winrt::Windows::Security::Credentials::KeyCredentialManager;
using winrt::Windows::Security::Credentials::KeyCredentialRetrievalResult;
using winrt::Windows::Security::Credentials::KeyCredentialStatus;
using winrt::Windows::Security::Cryptography::CryptographicBuffer;
using winrt::Windows::Storage::Streams::IBuffer;

std::string ToBytes(const IBuffer& buffer) {
  winrt::com_array<uint8_t> bytes;
  CryptographicBuffer::CopyToByteArray(buffer, bytes);
  std::string result(reinterpret_cast<const char*>(bytes.data()), bytes.size());
  if (bytes.size() > 0) SecureZeroMemory(bytes.data(), bytes.size());
  return result;
}

IBuffer FromBytes(const std::string& bytes) {
  const auto* first = reinterpret_cast<const uint8_t*>(bytes.data());
  return CryptographicBuffer::CreateFromByteArray(
      winrt::array_view<const uint8_t>(first, first + bytes.size()));
}

void Check(KeyCredentialStatus status, const char* what) {
  switch (status) {
    case KeyCredentialStatus::Success:
      return;
    case KeyCredentialStatus::UserCanceled:
    case KeyCredentialStatus::UserPrefersPassword:
      throw MakeError(error_code::kAuthFailed,
                      std::string(what) + ": the user cancelled Windows Hello.");
    case KeyCredentialStatus::SecurityDeviceLocked:
      throw MakeError(error_code::kAuthFailed,
                      std::string(what) +
                          ": Windows Hello is locked after too many failed "
                          "attempts.");
    case KeyCredentialStatus::NotFound:
      throw MakeError(error_code::kKeyInvalidated,
                      std::string(what) +
                          ": the Windows Hello key of this store is gone "
                          "(Windows Hello was reset). Delete the protected "
                          "values and write them again.");
    default:
      throw MakeError(error_code::kUnknown,
                      std::string(what) + ": Windows Hello failed with status " +
                          std::to_string(static_cast<int>(status)) + ".");
  }
}

// The Hello dialog of a desktop app can open behind its window. Brings it
// to the front while the prompt is up; best effort.
class PromptToFront {
 public:
  PromptToFront()
      : thread_([this] {
          for (int i = 0; i < 200 && !done_; ++i) {
            HWND dialog = FindWindowW(L"Credential Dialog Xaml Host", nullptr);
            if (dialog != nullptr) {
              SetForegroundWindow(dialog);
              return;
            }
            Sleep(50);
          }
        }) {}
  ~PromptToFront() {
    done_ = true;
    thread_.join();
  }
  PromptToFront(const PromptToFront&) = delete;
  PromptToFront& operator=(const PromptToFront&) = delete;

 private:
  std::atomic<bool> done_{false};
  std::thread thread_;
};

}  // namespace

HelloSecret WindowsHelloProvider::Unlock(const std::wstring& name,
                                         const std::string& challenge,
                                         bool create) {
  try {
    if (!KeyCredentialManager::IsSupportedAsync().get()) {
      throw MakeError(error_code::kKeystoreUnavailable,
                      "Windows Hello is not set up for this user.");
    }
    KeyCredentialRetrievalResult opened =
        KeyCredentialManager::OpenAsync(name).get();
    if (opened.Status() == KeyCredentialStatus::NotFound && create) {
      PromptToFront front;
      opened = KeyCredentialManager::RequestCreateAsync(
                   name, KeyCredentialCreationOption::FailIfExists)
                   .get();
      if (opened.Status() == KeyCredentialStatus::CredentialAlreadyExists) {
        opened = KeyCredentialManager::OpenAsync(name).get();
      }
    }
    Check(opened.Status(), "Opening the Windows Hello key");
    const KeyCredential credential = opened.Credential();
    std::string signature;
    {
      PromptToFront front;
      const auto signed_result =
          credential.RequestSignAsync(FromBytes(challenge)).get();
      Check(signed_result.Status(), "Windows Hello");
      signature = ToBytes(signed_result.Result());
    }
    internal::ScopedWipe wipe_signature(signature);
    return DeriveHelloSecret(ToBytes(credential.RetrievePublicKey()), signature);
  } catch (const winrt::hresult_error& error) {
    throw internal::StatusError(error_code::kKeystoreUnavailable,
                                "Windows Hello failed",
                                static_cast<int64_t>(error.code().value),
                                native_type::kHresult);
  }
}

HelloSecret DeferredHelloProvider::Unlock(const std::wstring&,
                                          const std::string&, bool) {
  throw MakeError(error_code::kNeedsHello,
                  "Windows Hello cannot prompt on the platform thread.");
}

std::string HelloAvailability() {
  try {
    return KeyCredentialManager::IsSupportedAsync().get() ? "deviceCredential"
                                                          : "none";
  } catch (const winrt::hresult_error&) {
    return "none";
  }
}

}  // namespace crossvault_windows
