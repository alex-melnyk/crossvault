// Calls the 1.x plugin (see legacy_v1_plugin.cpp).

#ifndef CROSSVAULT_WINDOWS_TEST_LEGACY_V1_PLUGIN_H_
#define CROSSVAULT_WINDOWS_TEST_LEGACY_V1_PLUGIN_H_

#include <flutter/encodable_value.h>

#include <string>

namespace legacy_v1 {

struct CallResult {
  bool ok = false;
  flutter::EncodableValue value;
  std::string error_code;
  std::string error_message;
};

// Runs one method call through the 1.x plugin, with 1.x arguments
// (`key`, `value`, `prefix`, `persist`, `useTPM`).
CallResult Call(const std::string& method, const flutter::EncodableMap& args);

}  // namespace legacy_v1

#endif  // CROSSVAULT_WINDOWS_TEST_LEGACY_V1_PLUGIN_H_
