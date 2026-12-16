/// The method-channel contract between the Dart side and the native
/// implementations.
///
/// Native code (Swift, Kotlin, C++) must use exactly these strings. Changing
/// any of them is a breaking change for every platform package.
///
/// ## Channel
///
/// One `MethodChannel` named [name] (`crossvault`), standard codec.
///
/// ## Methods
///
/// Every call gets one argument map. The Dart side always sends every option
/// key of the platform's options class with its default filled in, so
/// natives do not need their own defaults; they should still fall back to
/// the documented defaults if a key is absent.
///
/// | Method | Arguments | Result |
/// |---|---|---|
/// | [existsKey] | [argKey] + options | `bool`. `true` if an item exists, even if it cannot be decrypted. `false` only when the store says "not found"; any other failure is an error. |
/// | [getValue] | [argKey] + options | `String?`. `null` only for a missing item. An empty string is a valid value and must round-trip. |
/// | [setValue] | [argKey], [argValue] + options | `null`. Returns only after the value is durably stored. Creates or replaces the item. |
/// | [deleteValue] | [argKey] + options | `null`. Succeeds when the item does not exist. |
/// | [readAll] | optional [argKeyPrefix] + options | `Map<String, String>` of every item in the store whose key starts with the prefix (all items when absent/null). If any item cannot be read, fail with `dataCorrupted` / `keyInvalidated` and list the keys in [detailUnreadableKeys]; never drop them silently. |
/// | [deleteAll] | optional [argKeyPrefix] + options | `null`. Deletes every item in the store whose key starts with the prefix (all items of the store when absent/null). Never touches other stores (other service, access group, preferences file or namespace). |
/// | [authenticationAvailability] | options | `String`: an `AuthenticationAvailability` name (`none`, `deviceCredential`, `biometric`). Never prompts. |
///
/// Prefix matching is a case-sensitive `startsWith` on the key string.
///
/// ## Authentication
///
/// iOS, macOS, Android and Windows also receive [argRequireAuthentication]
/// and the prompt texts ([argPromptTitle], [argPromptSubtitle],
/// [argPromptReason], [argPromptCancel]) on every call.
///
/// * [setValue] binds the item to [argRequireAuthentication]
///   (a `CrossvaultAuthentication` name); `none` writes a plain item and
///   replaces a protected one. A requirement the device cannot meet fails
///   with `keystoreUnavailable`; one the platform cannot meet fails with
///   `unsupported`, never with a weaker item.
/// * [getValue] and [readAll] show the system prompt for protected items
///   (at most one prompt per call and protection level) and fail with
///   `authFailed` on cancel or failure, `keyInvalidated` when enrollment
///   changed. [readAll] returns protected and plain items together; a
///   failed prompt fails the whole call.
/// * [existsKey], [deleteValue], [deleteAll] and
///   [authenticationAvailability] never prompt.
/// * Which other calls prompt depends on the platform: see the platform
///   READMEs.
///
/// ## Options
///
/// See the option classes for meaning and defaults:
///
/// * iOS (`IOSOptions`): [argService], [argAccessGroup] (nullable),
///   [argAccessibility], [argSynchronizable].
/// * macOS (`MacOSOptions`): the iOS keys plus [argUseDataProtectionKeychain]
///   and [argMigrateFromFileKeychain].
/// * Android (`AndroidOptions`): [argSharedPreferencesName],
///   [argResetOnError], [argBackend], [argMigrateFromEncryptedSharedPreferences].
/// * Windows (`WindowsOptions`): [argNamespace], [argBackend],
///   [argMigrateFromCredentialManager], [argStorageDirectory] (nullable),
///   [argPersist], [argUseTPM].
/// * Linux (`LinuxOptions`): [argNamespace] (nullable: the native side then
///   uses the application ID), [argCollection].
///
/// On Linux, [argValue] and the values returned by [getValue] and [readAll]
/// are UTF-8 bytes (`Uint8List`), not strings: the Linux embedder's standard
/// codec ends a string at the first U+0000.
///
/// Enum values are sent as their Dart `name` (for example
/// `afterFirstUnlockThisDeviceOnly`, `keystore`, `dpapiFile`).
///
/// ## Errors
///
/// Natives report failures with an error whose code is a
/// `CrossvaultErrorCode` name, a message, and optionally a details map with
/// the `detail*` keys below.
abstract final class CrossvaultChannel {
  /// The method channel name.
  static const String name = 'crossvault';

  // Methods.

  /// Method: does an item exist.
  static const String existsKey = 'existsKey';

  /// Method: read one value.
  static const String getValue = 'getValue';

  /// Method: write one value.
  static const String setValue = 'setValue';

  /// Method: delete one value.
  static const String deleteValue = 'deleteValue';

  /// Method: read every value, optionally filtered by key prefix.
  static const String readAll = 'readAll';

  /// Method: delete every value, optionally filtered by key prefix.
  static const String deleteAll = 'deleteAll';

  /// Method: which user authentication the device offers.
  static const String authenticationAvailability = 'authenticationAvailability';

  // Common arguments.

  /// Argument (`String`): the item key. Non-empty, no control characters
  /// (U+0000-U+001F, U+007F); validated on the Dart side.
  static const String argKey = 'key';

  /// Argument (`String`): the value to store.
  static const String argValue = 'value';

  /// Argument (`String?`): key prefix filter for [readAll] / [deleteAll].
  static const String argKeyPrefix = 'keyPrefix';

  // iOS / macOS arguments.

  /// Argument (`String`): `kSecAttrService`.
  static const String argService = 'service';

  /// Argument (`String?`): `kSecAttrAccessGroup`.
  static const String argAccessGroup = 'accessGroup';

  /// Argument (`String`): `IOSAccessibility` / `MacOSAccessibility` name,
  /// mapped to `kSecAttrAccessible*`.
  static const String argAccessibility = 'accessibility';

  /// Argument (`bool`): `kSecAttrSynchronizable` for writes.
  static const String argSynchronizable = 'synchronizable';

  /// Argument (`bool`, macOS): set `kSecUseDataProtectionKeychain`.
  static const String argUseDataProtectionKeychain =
      'useDataProtectionKeychain';

  /// Argument (`bool`, macOS): move items found in the file-based keychain
  /// into the data-protection keychain.
  static const String argMigrateFromFileKeychain = 'migrateFromFileKeychain';

  // Android arguments.

  /// Argument (`String`): store name.
  static const String argSharedPreferencesName = 'sharedPreferencesName';

  /// Argument (`bool`): wipe the store on an unrecoverable key error.
  static const String argResetOnError = 'resetOnError';

  /// Argument (`String`): `AndroidStorageBackend` / `WindowsStorageBackend`
  /// name.
  static const String argBackend = 'backend';

  /// Argument (`bool`): move items from the 1.x EncryptedSharedPreferences
  /// file into the Keystore backend.
  static const String argMigrateFromEncryptedSharedPreferences =
      'migrateFromEncryptedSharedPreferences';

  // Windows arguments.

  /// Argument (`String`): store namespace (`WindowsOptions.prefix`,
  /// `LinuxOptions.prefix`). `String?` on Linux, where `null` selects the
  /// application ID.
  ///
  /// Named `prefix` in 1.x; renamed on the wire so it cannot be confused
  /// with [argKeyPrefix].
  static const String argNamespace = 'namespace';

  /// Argument (`bool`): read legacy Credential Manager entries and move
  /// them into the DPAPI file store.
  static const String argMigrateFromCredentialManager =
      'migrateFromCredentialManager';

  /// Argument (`String?`): absolute directory for the DPAPI file store.
  static const String argStorageDirectory = 'storageDirectory';

  /// Argument (`String`): `WindowsPersist` name (Credential Manager backend
  /// only).
  static const String argPersist = 'persist';

  /// Argument (`bool`): protect values with the TPM.
  static const String argUseTPM = 'useTPM';

  // Linux arguments.

  /// Argument (`String`): Secret Service collection, an alias (`default`,
  /// `session`) or a collection object path (`LinuxOptions.collection`).
  static const String argCollection = 'collection';

  // Authentication arguments (iOS, macOS, Android, Windows).

  /// Argument (`String`): `CrossvaultAuthentication` name for [setValue].
  static const String argRequireAuthentication = 'requireAuthentication';

  /// Argument (`String`): prompt title (`AuthenticationPrompt.title`).
  static const String argPromptTitle = 'promptTitle';

  /// Argument (`String?`): prompt subtitle.
  static const String argPromptSubtitle = 'promptSubtitle';

  /// Argument (`String`): prompt reason, the main text.
  static const String argPromptReason = 'promptReason';

  /// Argument (`String`): label of the prompt's cancel button.
  static const String argPromptCancel = 'promptCancel';

  // Error details keys.

  /// Error detail (`int`): OS status (OSStatus, Win32 error, HRESULT, GError
  /// code).
  static const String detailNativeStatus = 'nativeStatus';

  /// Error detail (`String`): native exception class or error domain (the
  /// GError domain on Linux).
  static const String detailNativeType = 'nativeType';

  /// Error detail (`List<String>`): keys `readAll` could not read.
  static const String detailUnreadableKeys = 'unreadableKeys';

  /// Error detail (`bool`): the store was wiped because `resetOnError` is
  /// on.
  static const String detailStoreReset = 'storeReset';
}
