#ifndef FLUTTER_PLUGIN_CROSSVAULT_LINUX_PLUGIN_PRIVATE_H_
#define FLUTTER_PLUGIN_CROSSVAULT_LINUX_PLUGIN_PRIVATE_H_

// The method-channel glue, exposed for the unit tests.

#include <flutter_linux/flutter_linux.h>

#include <optional>
#include <string>

#include "vault.h"

namespace crossvault_linux {

// The store used when LinuxOptions.prefix is null: the application ID of the
// default GApplication, else the program name, else `crossvault`.
std::string DefaultStore();

// Reads a method call of the `crossvault` channel (see CrossvaultChannel in
// crossvault_platform_interface). Returns nullopt for an unknown method and
// throws VaultError (invalidArgument) for bad arguments.
std::optional<Request> ParseRequest(const std::string& method, FlValue* args);

// The channel response for `response`. Values are sent as Uint8List (UTF-8)
// because FlValue strings end at U+0000.
FlMethodResponse* ToMethodResponse(const Response& response);

}  // namespace crossvault_linux

#endif  // FLUTTER_PLUGIN_CROSSVAULT_LINUX_PLUGIN_PRIVATE_H_
