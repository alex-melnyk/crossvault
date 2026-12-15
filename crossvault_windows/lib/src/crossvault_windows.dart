import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';

/// The Windows implementation of [CrossvaultPlatform].
///
/// Uses the `crossvault` method channel described in [CrossvaultChannel].
/// Calls without WindowsOptions (or with another platform's options) use the
/// [WindowsOptions] defaults, so the native side always receives every option key.
class CrossvaultWindows extends MethodChannelCrossvault {
  /// Creates the Windows implementation.
  CrossvaultWindows({super.channel});

  /// Registers this class as the default instance of [CrossvaultPlatform].
  static void registerWith() {
    CrossvaultPlatform.instance = CrossvaultWindows();
  }

  @override
  WindowsOptions resolveOptions(CrossvaultOptions? options) =>
      options is WindowsOptions ? options : const WindowsOptions();
}
