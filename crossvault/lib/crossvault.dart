/// Secure storage for Flutter on iOS, macOS, Android, Windows, Linux and the
/// web.
library;

import 'dart:async';

import 'package:crossvault/src/flutter_secure_storage_import.dart';
import 'package:crossvault/src/operation_queue.dart';
import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

export 'package:crossvault_platform_interface/crossvault_platform_interface.dart'
    show
        AndroidOptions,
        AndroidStorageBackend,
        AuthenticationAvailability,
        AuthenticationPrompt,
        CrossvaultAuthentication,
        CrossvaultConfig,
        CrossvaultErrorCode,
        CrossvaultException,
        CrossvaultOptions,
        FlutterSecureStorageSource,
        IOSAccessibility,
        IOSOptions,
        LinuxOptions,
        MacOSAccessibility,
        MacOSOptions,
        WebOptions,
        WindowsOptions,
        WindowsPersist,
        WindowsStorageBackend;
export 'package:crossvault/src/flutter_secure_storage_import.dart'
    show CrossvaultImportReport;

/// Secure key-value storage backed by the platform's key store.
///
/// | Platform | Storage |
/// |---|---|
/// | iOS | Keychain generic passwords |
/// | macOS | Data-protection Keychain generic passwords |
/// | Android | AES-256-GCM, key in Android Keystore |
/// | Windows | DPAPI-encrypted files in `%LOCALAPPDATA%` |
/// | Linux | Secret Service items (GNOME Keyring, KWallet) through libsecret |
/// | Web | AES-256-GCM (Web Crypto), non-extractable key in IndexedDB |
///
/// Defaults keep every value on the device: no iCloud sync, `ThisDeviceOnly`
/// Keychain classes, no Android backup, no roaming on Windows.
///
/// ## Guarantees
///
/// * Every method throws only [CrossvaultException].
/// * [getValue] returns `null` only when the key does not exist; a value
///   that exists but cannot be read throws.
/// * Calls from all [Crossvault] instances in an isolate run one at a time,
///   in the order they were made. The native side also serializes calls
///   from other isolates and engines in the process.
///
/// ```dart
/// await Crossvault.init(
///   config: const CrossvaultConfig(
///     android: AndroidOptions(sharedPreferencesName: 'my_app'),
///   ),
/// );
///
/// final vault = Crossvault();
/// await vault.setValue('db_passphrase', passphrase);
/// final value = await vault.getValue('db_passphrase');
/// final account = await vault.readAll(prefix: 'account:42:');
/// await vault.deleteAll(prefix: 'account:42:');
/// ```
class Crossvault {
  /// Creates a handle to the store. All handles share the global
  /// configuration and the operation queue.
  Crossvault();

  static CrossvaultConfig? _globalConfig;

  static OperationQueue _queue = OperationQueue();

  /// The queue all calls go through. Visible for tests.
  @visibleForTesting
  static OperationQueue get queue => _queue;

  /// Sets the configuration used by every call.
  ///
  /// Options passed to a single call are merged over it field by field.
  static Future<void> init({CrossvaultConfig? config}) async {
    _globalConfig = config;
  }

  /// Clears the global configuration and starts a new operation queue.
  static void reset() {
    _globalConfig = null;
    _queue = OperationQueue();
  }

  /// The current global configuration.
  static CrossvaultConfig? get config => _globalConfig;

  CrossvaultOptions? _resolveOptions(CrossvaultConfig? callConfig) {
    final merged = (_globalConfig ?? const CrossvaultConfig()).merge(
      callConfig,
    );
    return merged.optionsFor(defaultTargetPlatform, isWeb: kIsWeb);
  }

  Future<T> _run<T>(Future<T> Function(CrossvaultPlatform platform) body) {
    return _queue.run(() async {
      try {
        return await body(CrossvaultPlatform.instance);
      } on CrossvaultException {
        rethrow;
      } on PlatformException catch (e, stackTrace) {
        Error.throwWithStackTrace(
          CrossvaultException.fromPlatformException(e),
          stackTrace,
        );
      } on MissingPluginException catch (e, stackTrace) {
        Error.throwWithStackTrace(
          CrossvaultException.fromMissingPlugin(e),
          stackTrace,
        );
      } on UnimplementedError catch (e, stackTrace) {
        Error.throwWithStackTrace(
          CrossvaultException(
            CrossvaultErrorCode.unsupported,
            message: e.message,
          ),
          stackTrace,
        );
      } on Exception catch (e, stackTrace) {
        Error.throwWithStackTrace(
          CrossvaultException(CrossvaultErrorCode.unknown, message: '$e'),
          stackTrace,
        );
      }
    });
  }

  /// Whether a value is stored under [key].
  ///
  /// Returns `false` only when the key does not exist. A key that exists but
  /// cannot be read right now (for example [CrossvaultErrorCode.deviceLocked])
  /// throws.
  Future<bool> existsKey(String key, {CrossvaultConfig? config}) {
    final options = _resolveOptions(config);
    return _run((p) => p.existsKey(key, options: options));
  }

  /// The value stored under [key], or `null` if there is none.
  ///
  /// Throws [CrossvaultException] when the value exists but cannot be read;
  /// never returns `null` in that case.
  ///
  /// A protected value shows the system prompt, with the texts of
  /// [CrossvaultConfig.authenticationPrompt]: a cancel or failure throws
  /// [CrossvaultErrorCode.authFailed], an enrollment change that
  /// invalidated it [CrossvaultErrorCode.keyInvalidated].
  Future<String?> getValue(String key, {CrossvaultConfig? config}) {
    final options = _resolveOptions(config);
    return _run((p) => p.getValue(key, options: options));
  }

  /// Stores [value] under [key], replacing any existing value.
  ///
  /// Completes after the value is durably stored. The empty string is a
  /// valid value.
  ///
  /// With [CrossvaultConfig.requireAuthentication], the value is bound to
  /// user authentication: later reads show the system prompt. Throws
  /// [CrossvaultErrorCode.keystoreUnavailable] when the device cannot meet
  /// the requirement (see [authenticationAvailability]) and
  /// [CrossvaultErrorCode.unsupported] on Linux and the web. A write without
  /// it replaces a protected value with a plain one. Android and Windows
  /// prompt on protected writes; iOS and macOS do not.
  Future<void> setValue(String key, String value, {CrossvaultConfig? config}) {
    final options = _resolveOptions(config);
    return _run((p) => p.setValue(key, value, options: options));
  }

  /// Deletes the value stored under [key]. Succeeds if there is none.
  Future<void> deleteValue(String key, {CrossvaultConfig? config}) {
    final options = _resolveOptions(config);
    return _run((p) => p.deleteValue(key, options: options));
  }

  /// Every value of the store whose key starts with [prefix], or every
  /// value when [prefix] is `null`.
  ///
  /// If any matching value cannot be read, throws [CrossvaultException]
  /// with [CrossvaultException.unreadableKeys]; nothing is dropped silently.
  ///
  /// Protected values are returned with the plain ones after one system
  /// prompt (per protection level); a cancelled prompt throws
  /// [CrossvaultErrorCode.authFailed] and returns nothing.
  Future<Map<String, String>> readAll({
    String? prefix,
    CrossvaultConfig? config,
  }) {
    final options = _resolveOptions(config);
    return _run((p) => p.readAll(prefix: prefix, options: options));
  }

  /// Deletes every value of the store whose key starts with [prefix], or
  /// every value of the store when [prefix] is `null`.
  ///
  /// Only the configured store is affected (iOS/macOS service and access
  /// group, Android store name, Windows namespace, Linux store and
  /// collection, web namespace).
  Future<void> deleteAll({String? prefix, CrossvaultConfig? config}) {
    final options = _resolveOptions(config);
    return _run((p) => p.deleteAll(prefix: prefix, options: options));
  }

  /// Overrides any `requireAuthentication` of the global configuration.
  static const _plainValues = CrossvaultConfig(
    requireAuthentication: CrossvaultAuthentication.none,
    ios: IOSOptions(requireAuthentication: CrossvaultAuthentication.none),
    macos: MacOSOptions(requireAuthentication: CrossvaultAuthentication.none),
    android: AndroidOptions(
      requireAuthentication: CrossvaultAuthentication.none,
    ),
    windows: WindowsOptions(
      requireAuthentication: CrossvaultAuthentication.none,
    ),
    web: WebOptions(requireAuthentication: CrossvaultAuthentication.none),
    linux: LinuxOptions(requireAuthentication: CrossvaultAuthentication.none),
  );

  /// Which user authentication the device offers right now, so the app can
  /// pick a [CrossvaultConfig.requireAuthentication] before writing. Never
  /// prompts.
  ///
  /// ```dart
  /// final level = await vault.authenticationAvailability();
  /// if (level.supports(CrossvaultAuthentication.biometricOnly)) {
  ///   await vault.setValue(
  ///     'token',
  ///     token,
  ///     config: const CrossvaultConfig(
  ///       requireAuthentication: CrossvaultAuthentication.biometricOnly,
  ///     ),
  ///   );
  /// }
  /// ```
  ///
  /// Linux and the web always answer [AuthenticationAvailability.none];
  /// Windows answers [AuthenticationAvailability.deviceCredential] when
  /// Windows Hello is set up (it cannot be limited to biometrics); macOS
  /// answers [AuthenticationAvailability.none] for the file-based keychain.
  Future<AuthenticationAvailability> authenticationAvailability({
    CrossvaultConfig? config,
  }) {
    final options = _resolveOptions(config);
    return _run((p) => p.authenticationAvailability(options: options));
  }

  /// Copies every value flutter_secure_storage stored into this store, on
  /// every platform, so an app can switch in one release.
  ///
  /// Reads flutter_secure_storage's own formats natively (9.x to 11.x, see
  /// FLUTTER_SECURE_STORAGE_FORMATS.md); the app does not need that plugin.
  /// Pass [source] when the app gave flutter_secure_storage non-default
  /// options. Values go to the store selected by [config] and the global
  /// configuration, like [setValue].
  ///
  /// Imported values are plain (no `requireAuthentication`) even when the
  /// global configuration sets one, so an import on start-up never shows a
  /// prompt and works on Linux and the web. To protect them, set
  /// [CrossvaultConfig.requireAuthentication] (or a platform's
  /// `requireAuthentication`) in [config]; the values are then checked with
  /// a single [readAll], which prompts once per protection level in the
  /// store, instead of one read per key.
  ///
  /// Safe to call on every start: a key crossvault already has is skipped,
  /// unless [overwrite] is set; an overwritten value takes the protection of
  /// this call, so `overwrite: true` without `requireAuthentication` in
  /// [config] makes a protected value plain. Each imported value is read
  /// back and compared. With [deleteSource], the imported and skipped values are
  /// deleted from flutter_secure_storage, only after every value was
  /// imported or skipped; when any key failed, the source is left
  /// untouched.
  ///
  /// Keys that cannot be imported are listed in
  /// [CrossvaultImportReport.failed]; the call throws
  /// [CrossvaultException] only when the source as a whole cannot be read
  /// (for example a locked keyring).
  ///
  /// ```dart
  /// final report = await Crossvault().importFromFlutterSecureStorage(
  ///   deleteSource: true,
  /// );
  /// if (!report.isComplete) log('Not imported: ${report.failed}');
  /// ```
  Future<CrossvaultImportReport> importFromFlutterSecureStorage({
    FlutterSecureStorageSource? source,
    bool overwrite = false,
    bool deleteSource = false,
    CrossvaultConfig? config,
  }) {
    final callOptions =
        config?.optionsFor(defaultTargetPlatform, isWeb: kIsWeb);
    final protect = callOptions?.requireAuthentication.isRequired ?? false;
    var options = _resolveOptions(config);
    if (!protect && (options?.requireAuthentication.isRequired ?? false)) {
      options = _resolveOptions(_plainValues.merge(config));
    }
    return _run(
      (p) => importFlutterSecureStorage(
        p,
        source: source ?? const FlutterSecureStorageSource(),
        options: options,
        overwrite: overwrite,
        deleteSource: deleteSource,
      ),
    );
  }
}
