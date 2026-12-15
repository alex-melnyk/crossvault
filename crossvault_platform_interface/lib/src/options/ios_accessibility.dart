/// iOS Keychain accessibility classes (`kSecAttrAccessible*`).
///
/// Determines when a keychain item can be read and whether it may leave the
/// device. Values ending in `ThisDeviceOnly` are never synced to iCloud
/// Keychain and are not restored from a backup onto another device.
///
/// The default is [afterFirstUnlockThisDeviceOnly]: readable by background
/// work (push handling) once the user unlocked the device after boot, and
/// never leaves the device.
enum IOSAccessibility {
  /// `kSecAttrAccessibleWhenUnlocked`: readable only while the device is
  /// unlocked. May be synced and restored to another device.
  whenUnlocked,

  /// `kSecAttrAccessibleAfterFirstUnlock`: readable after the first unlock
  /// since boot. May be synced and restored to another device. The 1.x
  /// default.
  afterFirstUnlock,

  /// `kSecAttrAccessibleAlways`: always readable.
  @Deprecated('Deprecated by Apple since iOS 12. Use afterFirstUnlock.')
  always,

  /// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
  whenUnlockedThisDeviceOnly,

  /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. The default.
  afterFirstUnlockThisDeviceOnly,

  /// `kSecAttrAccessibleAlwaysThisDeviceOnly`.
  @Deprecated(
    'Deprecated by Apple since iOS 12. Use afterFirstUnlockThisDeviceOnly.',
  )
  alwaysThisDeviceOnly,

  /// `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`: readable only while
  /// unlocked and only while a passcode is set. Removing the passcode
  /// deletes the item.
  whenPasscodeSetThisDeviceOnly;

  /// Whether the item is bound to this device (never synced or migrated).
  bool get isThisDeviceOnly => name.endsWith('ThisDeviceOnly');
}
