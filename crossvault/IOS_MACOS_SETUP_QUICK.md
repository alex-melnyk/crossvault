# iOS and macOS - Quick Setup

## Default: nothing to set up

```dart
final vault = Crossvault();
await vault.setValue('api_token', token);
```

Items are Keychain generic passwords with accessibility
`afterFirstUnlockThisDeviceOnly` and no iCloud sync: readable by background
work once the device was unlocked after boot, never synced, never restored
onto another device.

- **iOS:** works in any build, including the simulator.
- **macOS:** the data-protection keychain needs a signed app. Pick a team in
  Xcode (**Runner → Signing & Capabilities**). Unsigned builds get
  `CrossvaultErrorCode.missingEntitlement`; for local unsigned builds only,
  use `MacOSOptions(useDataProtectionKeychain: false)`. Details and a
  sample `.entitlements` file:
  [crossvault_macos README](../crossvault_macos/README.md#signing-and-entitlements).

## Share items with extensions or other apps

1. Xcode: **Signing & Capabilities → + Capability → Keychain Sharing**, add
   `$(AppIdentifierPrefix)com.example.shared` to every target that shares.
2. Dart, with your team ID:

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    ios: IOSOptions(accessGroup: 'ABCDE12345.com.example.shared'),
    macos: MacOSOptions(accessGroup: 'ABCDE12345.com.example.shared'),
  ),
);
```

## Read flutter_secure_storage items

```dart
const fss = CrossvaultConfig(
  ios: IOSOptions(service: 'flutter_secure_storage_service'),
  macos: MacOSOptions(service: 'flutter_secure_storage_service'),
);
final all = await vault.readAll(config: fss);
```

Add the same `accessGroup` if flutter_secure_storage used `groupId`.

## iCloud Keychain sync (opt-in, off by default)

Sync copies the item to every device signed in to the same Apple ID with
iCloud Keychain turned on. Use it only for values that should follow the
user, never for encryption keys or database passphrases.

```dart
await vault.setValue(
  'shared_preference_token',
  value,
  config: const CrossvaultConfig(
    ios: IOSOptions(
      synchronizable: true,
      accessibility: IOSAccessibility.afterFirstUnlock, // not *ThisDeviceOnly
    ),
    macos: MacOSOptions(
      synchronizable: true,
      accessibility: MacOSAccessibility.afterFirstUnlock,
    ),
  ),
);
```

- `synchronizable: true` with a `*ThisDeviceOnly` class throws
  `invalidArgument`. On macOS it also needs the data-protection keychain.
- No extra capability is needed; the user must have iCloud Keychain on.
  Apple does not say how fast items sync.
- Reads and deletes find an item whatever its sync flag. A later write
  without `synchronizable: true` turns sync off for that item.
- Deleting a synced item deletes it on every device.

## Errors to handle

| Code | When |
|---|---|
| `deviceLocked` | Read before the first unlock after boot (or while locked with a `whenUnlocked*` class). The item still exists. |
| `missingEntitlement` | macOS unsigned build, or an `accessGroup` not in the entitlements |
| `dataCorrupted` | The stored bytes are not UTF-8 |

More: [crossvault_ios](../crossvault_ios/README.md),
[crossvault_macos](../crossvault_macos/README.md),
[STORAGE_LAYOUT.md](STORAGE_LAYOUT.md).
