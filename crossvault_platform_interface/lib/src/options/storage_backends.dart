/// Android storage backends.
enum AndroidStorageBackend {
  /// Default since 2.0.0: one AES-256-GCM key per store in Android
  /// Keystore, ciphertext in a private SharedPreferences file. See
  /// STORAGE_LAYOUT.md.
  keystore,

  /// The 1.x format: `EncryptedSharedPreferences` from the deprecated
  /// `androidx.security:security-crypto`. Kept only for apps that cannot
  /// migrate yet.
  encryptedSharedPreferences,
}

/// Windows storage backends.
enum WindowsStorageBackend {
  /// Default since 2.0.0: one DPAPI-encrypted file per item under
  /// `%LOCALAPPDATA%`. No size limit beyond the disk. See
  /// STORAGE_LAYOUT.md.
  dpapiFile,

  /// The 1.x format: one Credential Manager generic credential per item.
  /// Values are limited to 2560 bytes (about 1280 UTF-16 characters) and
  /// are visible in the Credential Manager UI.
  credentialManager,
}
