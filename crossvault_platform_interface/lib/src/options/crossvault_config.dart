import 'package:crossvault_platform_interface/src/options/android_options.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:crossvault_platform_interface/src/options/ios_options.dart';
import 'package:crossvault_platform_interface/src/options/linux_options.dart';
import 'package:crossvault_platform_interface/src/options/macos_options.dart';
import 'package:crossvault_platform_interface/src/options/web_options.dart';
import 'package:crossvault_platform_interface/src/options/windows_options.dart';
import 'package:flutter/foundation.dart';

/// Options for every platform in one object.
///
/// Example:
/// ```dart
/// await Crossvault.init(
///   config: const CrossvaultConfig(
///     ios: IOSOptions(accessGroup: 'ABCDE12345.com.example.shared'),
///     macos: MacOSOptions(accessGroup: 'ABCDE12345.com.example.shared'),
///     android: AndroidOptions(sharedPreferencesName: 'my_secure_storage'),
///     windows: WindowsOptions(prefix: 'my_app'),
///     web: WebOptions(prefix: 'my_app'),
///     linux: LinuxOptions(prefix: 'my_app'),
///   ),
/// );
/// ```
class CrossvaultConfig {
  /// Creates a configuration with platform-specific options.
  const CrossvaultConfig({
    this.ios,
    this.macos,
    this.android,
    this.windows,
    this.web,
    this.linux,
  });

  /// Options for iOS.
  final IOSOptions? ios;

  /// Options for macOS.
  final MacOSOptions? macos;

  /// Options for Android.
  final AndroidOptions? android;

  /// Options for Windows.
  final WindowsOptions? windows;

  /// Options for the web, whatever the browser's operating system.
  final WebOptions? web;

  /// Options for Linux.
  final LinuxOptions? linux;

  /// The options for [platform], or `null` if none are set.
  ///
  /// When [isWeb] is `true` (pass `kIsWeb`), returns [web]: on the web,
  /// [platform] is the browser's operating system, not the storage in use.
  CrossvaultOptions? optionsFor(TargetPlatform platform, {bool isWeb = false}) {
    if (isWeb) return web;
    switch (platform) {
      case TargetPlatform.iOS:
        return ios;
      case TargetPlatform.macOS:
        return macos;
      case TargetPlatform.android:
        return android;
      case TargetPlatform.windows:
        return windows;
      case TargetPlatform.linux:
        return linux;
      case TargetPlatform.fuchsia:
        return null;
    }
  }

  /// Merges this config with [other].
  ///
  /// For each platform, the options are merged field by field: fields set
  /// in [other] win, other fields keep this config's values.
  CrossvaultConfig merge(CrossvaultConfig? other) {
    if (other == null) return this;
    return CrossvaultConfig(
      ios: _merge(ios, other.ios),
      macos: _merge(macos, other.macos),
      android: _merge(android, other.android),
      windows: _merge(windows, other.windows),
      web: _merge(web, other.web),
      linux: _merge(linux, other.linux),
    );
  }

  static T? _merge<T extends CrossvaultOptions>(T? base, T? other) {
    if (base == null) return other;
    if (other == null) return base;
    return base.merge(other) as T;
  }

  @override
  String toString() {
    return 'CrossvaultConfig(ios: $ios, macos: $macos, android: $android, '
        'windows: $windows, linux: $linux, web: $web)';
  }
}
