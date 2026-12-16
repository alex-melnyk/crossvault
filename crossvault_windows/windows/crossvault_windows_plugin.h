#ifndef FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_PLUGIN_H_
#define FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_PLUGIN_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <functional>
#include <memory>

namespace crossvault_windows {

// The `crossvault` method channel (see CrossvaultChannel in
// crossvault_platform_interface). Calls run on the platform thread; each one
// is a few file or Credential Manager operations. A call that needs the
// Windows Hello prompt (a protected value) and authenticationAvailability
// run on a worker thread instead, and answer on the platform thread.
class CrossvaultWindowsPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  CrossvaultWindowsPlugin();

  virtual ~CrossvaultWindowsPlugin();

  // Disallow copy and assign.
  CrossvaultWindowsPlugin(const CrossvaultWindowsPlugin&) = delete;
  CrossvaultWindowsPlugin& operator=(const CrossvaultWindowsPlugin&) = delete;

  // Called when a method is called on this plugin's channel from Dart.
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

 private:
  using Result = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  // Runs `work` on a new worker thread in the multi-threaded apartment and
  // answers `result` on the platform thread.
  void RunOnWorker(std::function<flutter::EncodableValue()> work, Result result);

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam);

  // Message-only window of the platform thread: workers post their answers
  // to it.
  HWND window_ = nullptr;
};

}  // namespace crossvault_windows

#endif  // FLUTTER_PLUGIN_CROSSVAULT_WINDOWS_PLUGIN_H_
