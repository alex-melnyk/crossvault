import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';

/// The iOS implementation of [CrossvaultPlatform].
///
/// Uses the `crossvault` method channel described in [CrossvaultChannel].
/// Calls without IOSOptions (or with another platform's options) use the
/// [IOSOptions] defaults, so the native side always receives every option key.
class CrossvaultIos extends MethodChannelCrossvault {
  /// Creates the iOS implementation.
  CrossvaultIos({super.channel});

  /// Registers this class as the default instance of [CrossvaultPlatform].
  static void registerWith() {
    CrossvaultPlatform.instance = CrossvaultIos();
  }

  @override
  IOSOptions resolveOptions(CrossvaultOptions? options) =>
      options is IOSOptions ? options : const IOSOptions();
}
