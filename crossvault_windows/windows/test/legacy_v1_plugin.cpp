// Builds the crossvault_windows 1.0.0 plugin (test/legacy_v1, a verbatim copy
// of crossvault_windows/windows from the 1.x release) into the test runner
// under another namespace, so the tests can write Credential Manager items
// exactly as 1.x did and read them back with 2.x.

#define crossvault_windows crossvault_windows_v1
#include "legacy_v1/crossvault_windows_plugin.cpp"
#undef crossvault_windows

#include <flutter/method_result_functions.h>

#include "legacy_v1_plugin.h"

namespace legacy_v1 {

CallResult Call(const std::string& method, const flutter::EncodableMap& args) {
  CallResult call_result;
  crossvault_windows_v1::CrossvaultWindowsPlugin plugin;
  auto result = std::make_unique<
      flutter::MethodResultFunctions<flutter::EncodableValue>>(
      [&](const flutter::EncodableValue* value) {
        call_result.ok = true;
        if (value != nullptr) call_result.value = *value;
      },
      [&](const std::string& code, const std::string& message,
          const flutter::EncodableValue*) {
        call_result.error_code = code;
        call_result.error_message = message;
      },
      [&]() { call_result.error_code = "notImplemented"; });
  plugin.HandleMethodCall(
      flutter::MethodCall<flutter::EncodableValue>(
          method, std::make_unique<flutter::EncodableValue>(args)),
      std::move(result));
  return call_result;
}

}  // namespace legacy_v1
