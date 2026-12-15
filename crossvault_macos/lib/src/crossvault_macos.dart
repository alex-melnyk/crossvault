import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';

/// The macOS implementation of [CrossvaultPlatform].
///
/// Uses the `crossvault` method channel described in [CrossvaultChannel].
/// Calls without MacOSOptions (or with another platform's options) use the
/// [MacOSOptions] defaults, so the native side always receives every option key.
class CrossvaultMacos extends MethodChannelCrossvault {
  /// Creates the macOS implementation.
  CrossvaultMacos({super.channel});

  /// Registers this class as the default instance of [CrossvaultPlatform].
  static void registerWith() {
    CrossvaultPlatform.instance = CrossvaultMacos();
  }

  @override
  MacOSOptions resolveOptions(CrossvaultOptions? options) =>
      options is MacOSOptions ? options : const MacOSOptions();
}
