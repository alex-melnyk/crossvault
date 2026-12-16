import 'package:crossvault_platform_interface/src/options/android_options.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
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
///
/// [requireAuthentication] and [authenticationPrompt] apply to every
/// platform; the same fields of a platform's options win over them:
///
/// ```dart
/// await vault.setValue(
///   'refresh_token',
///   token,
///   config: const CrossvaultConfig(
///     requireAuthentication: CrossvaultAuthentication.biometricOnly,
///     // Windows Hello cannot be limited to biometrics.
///     windows: WindowsOptions(
///       requireAuthentication:
///           CrossvaultAuthentication.biometricOrDeviceCredential,
///     ),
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
    this.requireAuthentication,
    this.authenticationPrompt,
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

  /// The authentication a value written with this config needs before it
  /// can be read, on every platform. `null` (unset) means
  /// [CrossvaultAuthentication.none] unless a platform's options set it.
  ///
  /// Read by `setValue` only; see [CrossvaultAuthentication] for what each
  /// platform does.
  final CrossvaultAuthentication? requireAuthentication;

  /// The texts of the system prompt, on every platform. Merged field by
  /// field under a platform's own `authenticationPrompt`.
  final AuthenticationPrompt? authenticationPrompt;

  /// The options for [platform], or `null` if none are set.
  ///
  /// When [isWeb] is `true` (pass `kIsWeb`), returns [web]: on the web,
  /// [platform] is the browser's operating system, not the storage in use.
  ///
  /// [requireAuthentication] and [authenticationPrompt] are applied to the
  /// result where the platform's options do not set them.
  CrossvaultOptions? optionsFor(TargetPlatform platform, {bool isWeb = false}) {
    final options = _platformOptionsFor(platform, isWeb: isWeb);
    if (requireAuthentication == null && authenticationPrompt == null) {
      return options;
    }
    final shared = _sharedOptionsFor(platform, isWeb: isWeb);
    return shared?.merge(options) ?? options;
  }

  CrossvaultOptions? _platformOptionsFor(
    TargetPlatform platform, {
    required bool isWeb,
  }) {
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

  /// Options of [platform] holding only the shared authentication fields.
  CrossvaultOptions? _sharedOptionsFor(
    TargetPlatform platform, {
    required bool isWeb,
  }) {
    final require = requireAuthentication;
    final prompt = authenticationPrompt;
    if (isWeb) {
      return WebOptions(
        requireAuthentication: require,
        authenticationPrompt: prompt,
      );
    }
    switch (platform) {
      case TargetPlatform.iOS:
        return IOSOptions(
          requireAuthentication: require,
          authenticationPrompt: prompt,
        );
      case TargetPlatform.macOS:
        return MacOSOptions(
          requireAuthentication: require,
          authenticationPrompt: prompt,
        );
      case TargetPlatform.android:
        return AndroidOptions(
          requireAuthentication: require,
          authenticationPrompt: prompt,
        );
      case TargetPlatform.windows:
        return WindowsOptions(
          requireAuthentication: require,
          authenticationPrompt: prompt,
        );
      case TargetPlatform.linux:
        return LinuxOptions(
          requireAuthentication: require,
          authenticationPrompt: prompt,
        );
      case TargetPlatform.fuchsia:
        return null;
    }
  }

  /// Merges this config with [other].
  ///
  /// For each platform, the options are merged field by field: fields set
  /// in [other] win, other fields keep this config's values. The same goes
  /// for [requireAuthentication] and the fields of [authenticationPrompt].
  CrossvaultConfig merge(CrossvaultConfig? other) {
    if (other == null) return this;
    return CrossvaultConfig(
      ios: _merge(ios, other.ios),
      macos: _merge(macos, other.macos),
      android: _merge(android, other.android),
      windows: _merge(windows, other.windows),
      web: _merge(web, other.web),
      linux: _merge(linux, other.linux),
      requireAuthentication:
          other.requireAuthentication ?? requireAuthentication,
      authenticationPrompt:
          authenticationPrompt?.merge(other.authenticationPrompt) ??
              other.authenticationPrompt,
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
        'windows: $windows, linux: $linux, web: $web, '
        'requireAuthentication: ${requireAuthentication?.name}, '
        'authenticationPrompt: $authenticationPrompt)';
  }
}
