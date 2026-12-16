//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <crossvault_linux/crossvault_linux_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) crossvault_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "CrossvaultLinuxPlugin");
  crossvault_linux_plugin_register_with_registrar(crossvault_linux_registrar);
}
