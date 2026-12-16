import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:flutter/services.dart';

/// Stable error codes reported by every crossvault implementation.
///
/// The wire value is the enum [name] (for example `deviceLocked`). Native
/// implementations must send exactly these strings as the `code` of the
/// `FlutterError` / `result.error(...)` they return. Any other code is mapped
/// to [unknown] (see [CrossvaultErrorCode.fromWire]).
///
/// | Code | Meaning | Typical native source |
/// |---|---|---|
/// | [itemNotFound] | An operation that needs an existing item found none. Not used by `getValue` (returns `null`) or `deleteValue` (succeeds). | `errSecItemNotFound` in an update-only path |
/// | [authFailed] | User authentication failed or was cancelled: the user dismissed the biometric / passcode / Windows Hello prompt, failed it, or is locked out, or no prompt could be shown (app in the background). The value is untouched; retry when the user asks. | `errSecAuthFailed`, `errSecUserCanceled`, `LAError.userCancel`, `BiometricPrompt.ERROR_USER_CANCELED`, `KeyCredentialStatus.UserCanceled` |
/// | [deviceLocked] | The item exists but cannot be read now because the device is locked (or not yet unlocked since boot). Retry after unlock. | `errSecInteractionNotAllowed` |
/// | [keystoreUnavailable] | The secure hardware or key store cannot be used right now (Keystore service error, TPM missing, DPAPI failure), or `requireAuthentication` asks for authentication the device does not have (no passcode / screen lock, no enrolled biometric, Windows Hello not set up). Data on disk is untouched. | `KeyStoreException`, `NTE_*`, `CryptProtectData` failure, `LAError.biometryNotEnrolled`, `BIOMETRIC_ERROR_NONE_ENROLLED` |
/// | [keyInvalidated] | The encryption key is gone or permanently invalidated, so stored values can never be decrypted (for example lock screen removed, biometric enrollment changed for a `biometricOnly` value, Windows Hello reset, app data restored on another device). | `KeyPermanentlyInvalidatedException`, missing Keystore alias with existing data, `KeyCredentialStatus.NotFound` |
/// | [dataCorrupted] | A stored value exists but cannot be decoded or authenticated. | `AEADBadTagException`, invalid UTF-8, bad DPAPI blob |
/// | [storageFull] | The write failed because the disk or store is full. | `errSecDiskFull`, `commit()` returned false on a full disk, `ERROR_DISK_FULL` |
/// | [valueTooLarge] | The value is larger than the selected backend can hold. | Credential Manager blob over 2560 bytes |
/// | [missingEntitlement] | The app lacks the entitlement / signing the store needs. | `errSecMissingEntitlement` (-34018) |
/// | [invalidArgument] | A key, value or option is invalid. | Dart-side validation, `errSecParam` |
/// | [unsupported] | The operation or option is not supported on this platform or build. | `MissingPluginException`, `notImplemented()` |
/// | [unknown] | Anything else. `CrossvaultException.nativeStatus` carries the OS status when known. | |
enum CrossvaultErrorCode {
  /// An operation that needs an existing item found none.
  ///
  /// `getValue` returns `null` and `deleteValue` succeeds for a missing key;
  /// they never report this code.
  itemNotFound,

  /// User authentication failed or was cancelled.
  authFailed,

  /// The device is locked, so the item cannot be accessed right now.
  ///
  /// The item still exists. Retry after the user unlocks the device. Never
  /// treat this as "no value".
  deviceLocked,

  /// The key store or secure hardware cannot be used right now.
  ///
  /// Stored data is left untouched.
  keystoreUnavailable,

  /// The encryption key was permanently invalidated or is missing.
  ///
  /// Stored values for this store can never be decrypted again.
  keyInvalidated,

  /// A stored value exists but cannot be decrypted or decoded.
  dataCorrupted,

  /// The write failed because the storage is full.
  storageFull,

  /// The value is larger than the selected backend supports.
  valueTooLarge,

  /// The app is missing an entitlement or code signature that the store
  /// requires (Apple platforms).
  missingEntitlement,

  /// A key, value or option is invalid.
  invalidArgument,

  /// The operation or option is not supported on this platform.
  unsupported,

  /// Any other error.
  unknown;

  /// The string sent over the method channel for this code.
  String get wireName => name;

  /// Maps a method-channel error code to a [CrossvaultErrorCode].
  ///
  /// Accepts the 2.x wire names and the codes used by 1.x implementations
  /// (`INVALID_ARGUMENT`, `KEYCHAIN_ERROR`, `STORAGE_ERROR`,
  /// `CREDENTIAL_ERROR`). Anything else maps to [unknown].
  static CrossvaultErrorCode fromWire(String? code) {
    if (code == null) return unknown;
    for (final value in values) {
      if (value.name == code) return value;
    }
    return _legacyCodes[code] ?? unknown;
  }

  static const Map<String, CrossvaultErrorCode> _legacyCodes = {
    'INVALID_ARGUMENT': invalidArgument,
    'KEYCHAIN_ERROR': unknown,
    'STORAGE_ERROR': unknown,
    'CREDENTIAL_ERROR': unknown,
  };
}

/// The only exception type thrown by crossvault operations.
///
/// Implementations map native failures to a [CrossvaultErrorCode]. A
/// `PlatformException` or `MissingPluginException` never reaches the app.
///
/// ```dart
/// try {
///   final passphrase = await vault.getValue('db_passphrase');
/// } on CrossvaultException catch (e) {
///   switch (e.code) {
///     case CrossvaultErrorCode.deviceLocked:
///       // Retry after unlock. The value still exists.
///     case CrossvaultErrorCode.keyInvalidated:
///       // The value is gone for good; ask the user to sign in again.
///     default:
///       rethrow;
///   }
/// }
/// ```
class CrossvaultException implements Exception {
  /// Creates an exception with the given [code].
  const CrossvaultException(
    this.code, {
    this.message,
    this.details,
    this.platformCode,
  });

  /// Converts a [PlatformException] from the method channel.
  factory CrossvaultException.fromPlatformException(PlatformException e) {
    return CrossvaultException(
      CrossvaultErrorCode.fromWire(e.code),
      message: e.message,
      details: e.details,
      platformCode: e.code,
    );
  }

  /// Converts a [MissingPluginException]: the platform has no
  /// implementation registered.
  factory CrossvaultException.fromMissingPlugin(MissingPluginException e) {
    return CrossvaultException(
      CrossvaultErrorCode.unsupported,
      message: e.message ?? 'No crossvault implementation for this platform.',
    );
  }

  /// The error category.
  final CrossvaultErrorCode code;

  /// Human-readable message from the platform. Not stable; do not parse.
  final String? message;

  /// Extra data from the platform.
  ///
  /// When it is a map, the keys in [CrossvaultChannel] (`detail*`) are
  /// defined; read them through [nativeStatus], [nativeType],
  /// [unreadableKeys] and [storeReset].
  final Object? details;

  /// The raw code received from the platform, for example `deviceLocked` or
  /// the 1.x `KEYCHAIN_ERROR`. `null` for errors raised on the Dart side.
  final String? platformCode;

  Map<Object?, Object?>? get _detailsMap =>
      details is Map ? details as Map<Object?, Object?> : null;

  /// The OS status code, when the platform reported one (OSStatus on Apple,
  /// Win32 error or HRESULT on Windows).
  int? get nativeStatus {
    final value = _detailsMap?[CrossvaultChannel.detailNativeStatus];
    return value is int ? value : null;
  }

  /// The native exception type, when the platform reported one (for example
  /// `android.security.keystore.KeyPermanentlyInvalidatedException`).
  String? get nativeType {
    final value = _detailsMap?[CrossvaultChannel.detailNativeType];
    return value is String ? value : null;
  }

  /// Keys that could not be read, reported by `readAll` together with
  /// [CrossvaultErrorCode.dataCorrupted] or
  /// [CrossvaultErrorCode.keyInvalidated].
  List<String> get unreadableKeys {
    final value = _detailsMap?[CrossvaultChannel.detailUnreadableKeys];
    if (value is List) return value.whereType<String>().toList();
    return const [];
  }

  /// `true` when the platform wiped the store because `resetOnError` was on.
  ///
  /// The data is gone; the exception is still thrown so the loss is never
  /// silent.
  bool get storeReset =>
      _detailsMap?[CrossvaultChannel.detailStoreReset] == true;

  @override
  String toString() {
    final buffer = StringBuffer('CrossvaultException(${code.name}');
    if (message != null) buffer.write(', $message');
    if (nativeStatus != null) buffer.write(', nativeStatus: $nativeStatus');
    buffer.write(')');
    return buffer.toString();
  }
}
