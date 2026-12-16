import 'dart:convert';

import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:flutter/foundation.dart';

/// Where flutter_secure_storage kept its data, for
/// `Crossvault.importFromFlutterSecureStorage`.
///
/// The defaults match flutter_secure_storage's defaults. Set a field only
/// when the app passed the matching flutter_secure_storage option; the
/// field names follow those options. Each platform reads only its own
/// fields.
///
/// The formats and the flutter_secure_storage versions that wrote them are
/// listed in FLUTTER_SECURE_STORAGE_FORMATS.md of the crossvault package.
@immutable
class FlutterSecureStorageSource {
  /// Creates a source. Every field defaults to flutter_secure_storage's
  /// own default.
  const FlutterSecureStorageSource({
    this.accountName = defaultAccountName,
    this.groupId,
    this.sharedPreferencesName = defaultSharedPreferencesName,
    this.preferencesKeyPrefix = defaultPreferencesKeyPrefix,
    this.storageNamespace,
    this.windowsDirectory,
    this.windowsLegacyPrefix,
    this.linuxApplicationId,
    this.webPublicKey = defaultWebPublicKey,
    this.webWrapKey,
    this.webWrapKeyIv,
    this.webUseSessionStorage = false,
  });

  /// flutter_secure_storage's default `accountName` (iOS, macOS).
  static const String defaultAccountName = 'flutter_secure_storage_service';

  /// flutter_secure_storage's default `sharedPreferencesName` (Android).
  static const String defaultSharedPreferencesName = 'FlutterSecureStorage';

  /// flutter_secure_storage's default `preferencesKeyPrefix` (Android).
  static const String defaultPreferencesKeyPrefix =
      'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg';

  /// flutter_secure_storage's default `publicKey` (web).
  static const String defaultWebPublicKey = 'FlutterSecureStorage';

  /// iOS / macOS: `IOSOptions.accountName` / `MacOsOptions.accountName`,
  /// the Keychain service (`kSecAttrService`).
  final String accountName;

  /// iOS / macOS: `groupId`, the Keychain access group, or `null` for the
  /// app's default group.
  final String? groupId;

  /// Android: `AndroidOptions.sharedPreferencesName` (9.x, 10.x).
  final String sharedPreferencesName;

  /// Android: `AndroidOptions.preferencesKeyPrefix`.
  final String preferencesKeyPrefix;

  /// Android: `AndroidOptions.storageNamespace` (10.1 and later). When set,
  /// it selects the data file, the wrapped-key file and the Keystore
  /// aliases, and [sharedPreferencesName] is ignored, as in
  /// flutter_secure_storage.
  final String? storageNamespace;

  /// Windows: the absolute directory that holds `flutter_secure_storage.dat`,
  /// or `null` for path_provider's `getApplicationSupportDirectory()`
  /// (`%APPDATA%\<CompanyName>\<ProductName>`).
  final String? windowsDirectory;

  /// Windows: the key prefix of the legacy native formats
  /// (flutter_secure_storage_windows 1.x and 2.x), or `null` for
  /// `<executable name>_VGhpcyBpcyB0aGUgcHJlZml4IGZv_`. Pass
  /// `<STORAGE_PREFIX>_VGhpcyBpcyB0aGUgcHJlZml4IGZv_` when the app's CMake
  /// set `STORAGE_PREFIX`, or `<BINARY_NAME>_...` when the binary name
  /// differs from the executable name.
  final String? windowsLegacyPrefix;

  /// Linux: the application ID flutter_secure_storage was built with
  /// (`APPLICATION_ID` in the app's CMakeLists.txt), or `null` for the ID of
  /// the running application.
  final String? linuxApplicationId;

  /// Web: `WebOptions.publicKey`.
  final String webPublicKey;

  /// Web: `WebOptions.wrapKey` (Base64), or `null` / empty when the key was
  /// not wrapped.
  final String? webWrapKey;

  /// Web: `WebOptions.wrapKeyIv` (Base64), used with [webWrapKey].
  final String? webWrapKeyIv;

  /// Web: `WebOptions.useSessionStorage`.
  final bool webUseSessionStorage;

  /// Throws [CrossvaultException] with [CrossvaultErrorCode.invalidArgument]
  /// for values that cannot select a store.
  void validate() {
    void require(bool ok, String message) {
      if (!ok) {
        throw CrossvaultException(
          CrossvaultErrorCode.invalidArgument,
          message: message,
        );
      }
    }

    require(accountName.isNotEmpty, 'accountName must not be empty.');
    require(
      sharedPreferencesName.isNotEmpty,
      'sharedPreferencesName must not be empty.',
    );
    require(
      preferencesKeyPrefix.isNotEmpty,
      'preferencesKeyPrefix must not be empty.',
    );
    require(webPublicKey.isNotEmpty, 'webPublicKey must not be empty.');
    final wrapKey = webWrapKey ?? '';
    final wrapKeyIv = webWrapKeyIv ?? '';
    require(
      wrapKey.isEmpty || wrapKeyIv.isNotEmpty,
      'webWrapKeyIv is required with webWrapKey.',
    );
  }

  /// The method-channel arguments (see [FlutterSecureStorageChannel]).
  Map<String, Object?> toChannelArguments() => {
        FlutterSecureStorageChannel.argAccountName: accountName,
        FlutterSecureStorageChannel.argGroupId: _nonEmpty(groupId),
        FlutterSecureStorageChannel.argSharedPreferencesName:
            sharedPreferencesName,
        FlutterSecureStorageChannel.argPreferencesKeyPrefix:
            preferencesKeyPrefix,
        FlutterSecureStorageChannel.argStorageNamespace:
            _nonEmpty(storageNamespace),
        FlutterSecureStorageChannel.argWindowsDirectory:
            _nonEmpty(windowsDirectory),
        FlutterSecureStorageChannel.argWindowsLegacyPrefix:
            _nonEmpty(windowsLegacyPrefix),
        FlutterSecureStorageChannel.argLinuxApplicationId:
            _nonEmpty(linuxApplicationId),
      };

  static String? _nonEmpty(String? value) =>
      value == null || value.isEmpty ? null : value;

  @override
  bool operator ==(Object other) =>
      other is FlutterSecureStorageSource &&
      other.accountName == accountName &&
      other.groupId == groupId &&
      other.sharedPreferencesName == sharedPreferencesName &&
      other.preferencesKeyPrefix == preferencesKeyPrefix &&
      other.storageNamespace == storageNamespace &&
      other.windowsDirectory == windowsDirectory &&
      other.windowsLegacyPrefix == windowsLegacyPrefix &&
      other.linuxApplicationId == linuxApplicationId &&
      other.webPublicKey == webPublicKey &&
      other.webWrapKey == webWrapKey &&
      other.webWrapKeyIv == webWrapKeyIv &&
      other.webUseSessionStorage == webUseSessionStorage;

  @override
  int get hashCode => Object.hash(
        accountName,
        groupId,
        sharedPreferencesName,
        preferencesKeyPrefix,
        storageNamespace,
        windowsDirectory,
        windowsLegacyPrefix,
        linuxApplicationId,
        webPublicKey,
        webWrapKey,
        webWrapKeyIv,
        webUseSessionStorage,
      );

  @override
  String toString() => 'FlutterSecureStorageSource('
      'accountName: $accountName, groupId: $groupId, '
      'sharedPreferencesName: $sharedPreferencesName, '
      'storageNamespace: $storageNamespace, '
      'windowsDirectory: $windowsDirectory, '
      'linuxApplicationId: $linuxApplicationId, '
      'webPublicKey: $webPublicKey, '
      'webUseSessionStorage: $webUseSessionStorage)';
}

/// What a platform read from flutter_secure_storage's storage.
@immutable
class FlutterSecureStorageData {
  /// Creates a result.
  const FlutterSecureStorageData({
    this.values = const {},
    this.failures = const {},
  });

  /// Parses the result of [FlutterSecureStorageChannel.readAll].
  ///
  /// Values may be strings or UTF-8 bytes (Linux); bytes that are not
  /// valid UTF-8 become a [CrossvaultErrorCode.dataCorrupted] failure.
  factory FlutterSecureStorageData.fromChannel(Object? raw) {
    if (raw == null) return const FlutterSecureStorageData();
    if (raw is! Map) {
      throw const CrossvaultException(
        CrossvaultErrorCode.unknown,
        message: 'fssReadAll returned an invalid result.',
      );
    }
    final values = <String, String>{};
    final failures = <String, CrossvaultException>{};
    final rawValues = raw[FlutterSecureStorageChannel.resultValues];
    if (rawValues is Map) {
      for (final entry in rawValues.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String) continue;
        if (value is String) {
          values[key] = value;
        } else if (value is Uint8List) {
          try {
            values[key] = utf8.decode(value);
          } on FormatException {
            failures[key] = const CrossvaultException(
              CrossvaultErrorCode.dataCorrupted,
              message: 'The value is not valid UTF-8.',
            );
          }
        } else {
          failures[key] = const CrossvaultException(
            CrossvaultErrorCode.dataCorrupted,
            message: 'The value is not a string.',
          );
        }
      }
    }
    final rawFailures = raw[FlutterSecureStorageChannel.resultFailures];
    if (rawFailures is Map) {
      for (final entry in rawFailures.entries) {
        final key = entry.key;
        if (key is! String) continue;
        final failure = entry.value;
        final code = failure is Map
            ? failure[FlutterSecureStorageChannel.failureCode]
            : null;
        final message = failure is Map
            ? failure[FlutterSecureStorageChannel.failureMessage]
            : null;
        failures[key] = CrossvaultException(
          CrossvaultErrorCode.fromWire(code is String ? code : null),
          message: message is String ? message : null,
          platformCode: code is String ? code : null,
        );
      }
    }
    return FlutterSecureStorageData(values: values, failures: failures);
  }

  /// The values that could be read, by key (without any prefix).
  final Map<String, String> values;

  /// The keys that exist but could not be read, with the reason.
  final Map<String, CrossvaultException> failures;
}

/// Method-channel names for reading flutter_secure_storage's data. Part of
/// the `crossvault` channel contract (see `CrossvaultChannel`).
///
/// | Method | Arguments | Result |
/// |---|---|---|
/// | [readAll] | the `arg*` source options | `{values: {key: value}, failures: {key: {code, message}}}`. Values are strings, or UTF-8 bytes on Linux. An unreadable key is a failure entry, not an error; an error means the source as a whole could not be read. A source that does not exist is an empty result. Must not create anything. |
/// | [delete] | the source options + [argKeys] | `null`. Deletes the values of those keys from the source. Missing keys are ignored. Keys, wrapped keys and other entries the format keeps are left alone. |
///
/// The web reads localStorage directly and does not use the channel.
abstract final class FlutterSecureStorageChannel {
  /// Method: read every value of the source.
  static const String readAll = 'fssReadAll';

  /// Method: delete values from the source.
  static const String delete = 'fssDelete';

  /// Argument (`String`): iOS / macOS Keychain service.
  static const String argAccountName = 'fssAccountName';

  /// Argument (`String?`): iOS / macOS access group.
  static const String argGroupId = 'fssGroupId';

  /// Argument (`String`): Android data file name.
  static const String argSharedPreferencesName = 'fssSharedPreferencesName';

  /// Argument (`String`): Android entry name prefix (without the `_`).
  static const String argPreferencesKeyPrefix = 'fssPreferencesKeyPrefix';

  /// Argument (`String?`): Android storage namespace.
  static const String argStorageNamespace = 'fssStorageNamespace';

  /// Argument (`String?`): Windows directory of `flutter_secure_storage.dat`.
  static const String argWindowsDirectory = 'fssWindowsDirectory';

  /// Argument (`String?`): Windows legacy key prefix.
  static const String argWindowsLegacyPrefix = 'fssWindowsLegacyPrefix';

  /// Argument (`String?`): Linux application ID.
  static const String argLinuxApplicationId = 'fssLinuxApplicationId';

  /// Argument (`List<String>`): keys to delete.
  static const String argKeys = 'fssKeys';

  /// Result key: the values.
  static const String resultValues = 'values';

  /// Result key: the failures.
  static const String resultFailures = 'failures';

  /// Failure key: the `CrossvaultErrorCode` wire name.
  static const String failureCode = 'code';

  /// Failure key: the message.
  static const String failureMessage = 'message';
}
