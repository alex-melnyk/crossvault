/// macOS Keychain accessibility classes (`kSecAttrAccessible*`).
///
/// Enforced by the data-protection keychain
/// (`MacOSOptions.useDataProtectionKeychain`, the default). The file-based
/// keychain ignores most of them.
///
/// Values ending in `ThisDeviceOnly` are never synced to iCloud Keychain.
/// The default is [afterFirstUnlockThisDeviceOnly].
enum MacOSAccessibility {
  /// `kSecAttrAccessibleWhenUnlocked`.
  whenUnlocked,

  /// `kSecAttrAccessibleAfterFirstUnlock`. The 1.x default.
  afterFirstUnlock,

  /// `kSecAttrAccessibleAlways`.
  @Deprecated('Deprecated by Apple since macOS 10.14. Use afterFirstUnlock.')
  always,

  /// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
  whenUnlockedThisDeviceOnly,

  /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. The default.
  afterFirstUnlockThisDeviceOnly,

  /// `kSecAttrAccessibleAlwaysThisDeviceOnly`.
  @Deprecated(
    'Deprecated by Apple since macOS 10.14. '
    'Use afterFirstUnlockThisDeviceOnly.',
  )
  alwaysThisDeviceOnly,

  /// `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`.
  whenPasscodeSetThisDeviceOnly;

  /// Whether the item is bound to this device (never synced).
  bool get isThisDeviceOnly => name.endsWith('ThisDeviceOnly');
}
