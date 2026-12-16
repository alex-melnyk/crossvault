import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:crossvault_platform_interface/src/options/storage_backends.dart';

/// Options for Android.
///
/// A store is identified by [sharedPreferencesName]. Each store has its own
/// Keystore key and its own file; see STORAGE_LAYOUT.md.
///
/// Defaults:
///
/// | Field | Default |
/// |---|---|
/// | [sharedPreferencesName] | `crossvault_secure_storage` ([defaultSharedPreferencesName], same as 1.x) |
/// | [resetOnError] | `false` (was `true` in 1.x) |
/// | [backend] | [AndroidStorageBackend.keystore] |
/// | [migrateFromEncryptedSharedPreferences] | `true` |
/// | [requireAuthentication] | [CrossvaultAuthentication.none] ([backend] `keystore` only) |
/// | [authenticationPrompt] | `null` (the [AuthenticationPrompt] defaults) |
///
/// Exclude the store files from Auto Backup and device transfer; a restored
/// file can never be decrypted because Keystore keys are not backed up.
class AndroidOptions extends CrossvaultOptions {
  /// Creates Android options. Omitted fields use the defaults above.
  const AndroidOptions({
    String? sharedPreferencesName,
    bool? resetOnError,
    AndroidStorageBackend? backend,
    bool? migrateFromEncryptedSharedPreferences,
    super.requireAuthentication,
    super.authenticationPrompt,
  })  : _sharedPreferencesName = sharedPreferencesName,
        _resetOnError = resetOnError,
        _backend = backend,
        _migrateFromEncryptedSharedPreferences =
            migrateFromEncryptedSharedPreferences;

  /// Store name used when none is given (the 1.x value).
  static const String defaultSharedPreferencesName =
      'crossvault_secure_storage';

  final String? _sharedPreferencesName;
  final bool? _resetOnError;
  final AndroidStorageBackend? _backend;
  final bool? _migrateFromEncryptedSharedPreferences;

  /// The store name. Each name is a separate store with its own key.
  ///
  /// Letters, digits, `.`, `_` and `-` only.
  String get sharedPreferencesName =>
      _sharedPreferencesName ?? defaultSharedPreferencesName;

  /// Whether to delete the store when its key is permanently invalidated or
  /// its data cannot be decrypted. Defaults to `false`.
  ///
  /// When `false`, the error is thrown (`keyInvalidated`, `dataCorrupted`)
  /// and the files stay on disk. When `true`, the affected store is wiped
  /// and the error is **still thrown** with
  /// `CrossvaultException.storeReset == true`, so the loss is never silent.
  bool get resetOnError => _resetOnError ?? false;

  /// The storage backend. Defaults to [AndroidStorageBackend.keystore].
  AndroidStorageBackend get backend =>
      _backend ?? AndroidStorageBackend.keystore;

  /// Whether to move items from the 1.x EncryptedSharedPreferences file of
  /// the same name into the [AndroidStorageBackend.keystore] store on first
  /// use. Defaults to `true`. The old file is deleted only after every item
  /// was copied and read back.
  bool get migrateFromEncryptedSharedPreferences =>
      _migrateFromEncryptedSharedPreferences ?? true;

  @override
  AndroidOptions merge(CrossvaultOptions? other) {
    if (other is! AndroidOptions) return this;
    return AndroidOptions(
      sharedPreferencesName:
          other._sharedPreferencesName ?? _sharedPreferencesName,
      resetOnError: other._resetOnError ?? _resetOnError,
      backend: other._backend ?? _backend,
      migrateFromEncryptedSharedPreferences:
          other._migrateFromEncryptedSharedPreferences ??
              _migrateFromEncryptedSharedPreferences,
      requireAuthentication:
          other.requireAuthenticationIfSet ?? requireAuthenticationIfSet,
      authenticationPrompt: mergePrompt(other),
    );
  }

  @override
  Map<String, Object?> toChannelArguments() => {
        CrossvaultChannel.argSharedPreferencesName: sharedPreferencesName,
        CrossvaultChannel.argResetOnError: resetOnError,
        CrossvaultChannel.argBackend: backend.name,
        CrossvaultChannel.argMigrateFromEncryptedSharedPreferences:
            migrateFromEncryptedSharedPreferences,
        ...authenticationArguments(),
      };

  static final RegExp _validName = RegExp(r'^[A-Za-z0-9._-]+$');

  @override
  void validate() {
    if (!_validName.hasMatch(sharedPreferencesName)) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'AndroidOptions.sharedPreferencesName '
            '"$sharedPreferencesName" must be non-empty and use only '
            'letters, digits, ".", "_" and "-".',
      );
    }
    if (requireAuthentication.isRequired &&
        backend != AndroidStorageBackend.keystore) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'AndroidOptions.requireAuthentication needs '
            'AndroidStorageBackend.keystore.',
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AndroidOptions &&
      other.sharedPreferencesName == sharedPreferencesName &&
      other.resetOnError == resetOnError &&
      other.backend == backend &&
      other.migrateFromEncryptedSharedPreferences ==
          migrateFromEncryptedSharedPreferences &&
      authenticationEquals(other);

  @override
  int get hashCode => Object.hash(
        sharedPreferencesName,
        resetOnError,
        backend,
        migrateFromEncryptedSharedPreferences,
        authenticationHashCode,
      );

  @override
  String toString() => 'AndroidOptions('
      'sharedPreferencesName: $sharedPreferencesName, '
      'resetOnError: $resetOnError, backend: ${backend.name}, '
      'migrateFromEncryptedSharedPreferences: '
      '$migrateFromEncryptedSharedPreferences$authenticationToString)';
}
