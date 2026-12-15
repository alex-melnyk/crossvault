import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';

/// The Android implementation of [CrossvaultPlatform].
///
/// Uses the `crossvault` method channel described in [CrossvaultChannel].
/// Calls without AndroidOptions (or with another platform's options) use the
/// [AndroidOptions] defaults, so the native side always receives every option key.
class CrossvaultAndroid extends MethodChannelCrossvault {
  /// Creates the Android implementation.
  CrossvaultAndroid({super.channel});

  /// Registers this class as the default instance of [CrossvaultPlatform].
  static void registerWith() {
    CrossvaultPlatform.instance = CrossvaultAndroid();
  }

  @override
  AndroidOptions resolveOptions(CrossvaultOptions? options) =>
      options is AndroidOptions ? options : const AndroidOptions();
}
