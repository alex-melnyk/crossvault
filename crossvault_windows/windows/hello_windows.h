// Windows Hello through KeyCredentialManager. Kept apart from vault.cpp, so
// the storage layer and its tests do not depend on WinRT.

#ifndef FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_HELLO_WINDOWS_H_
#define FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_HELLO_WINDOWS_H_

#include <string>

#include "vault.h"

namespace crossvault_windows {

// Shows the Windows Hello prompt and waits for it. Blocking: use it on a
// worker thread that joined the multi-threaded apartment, never on the
// platform thread.
class WindowsHelloProvider : public HelloProvider {
 public:
  HelloSecret Unlock(const std::wstring& name, const std::string& challenge,
                     bool create) override;
};

// For the platform thread, which must not wait for a prompt: throws
// kNeedsHello, so the plugin runs the call again on a worker thread.
class DeferredHelloProvider : public HelloProvider {
 public:
  HelloSecret Unlock(const std::wstring& name, const std::string& challenge,
                     bool create) override;
};

// "deviceCredential" when Windows Hello is set up for this user, otherwise
// "none". Never prompts. Blocking, like WindowsHelloProvider.
std::string HelloAvailability();

}  // namespace crossvault_windows

#endif  // FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_HELLO_WINDOWS_H_
