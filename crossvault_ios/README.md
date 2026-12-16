# crossvault_ios

The iOS implementation of [`crossvault`][1]. Values are stored as Keychain
generic passwords. By default they never leave the device: accessibility
`afterFirstUnlockThisDeviceOnly`, no iCloud Keychain sync.

This package is [endorsed][2]: depend on `crossvault` and it is included
automatically. Add it to your `pubspec.yaml` only if you import it directly.

## What is stored

One generic password per key (`kSecClassGenericPassword`):

| Attribute | Value |
|---|---|
| `kSecAttrService` | `IOSOptions.service`, default `io.alexmelnyk.crossvault` |
| `kSecAttrAccount` | the key |
| `kSecAttrAccessGroup` | `IOSOptions.accessGroup`, or the app's default group |
| `kSecValueData` | the value as UTF-8 |
| `kSecAttrAccessible` | `IOSOptions.accessibility`, default `afterFirstUnlockThisDeviceOnly` |
| `kSecAttrSynchronizable` | `IOSOptions.synchronizable`, default `false` |

The layout is a stable contract; native code in the app or in an extension
can read the same items. See [STORAGE_LAYOUT.md][3].

The Keychain encrypts items with keys protected by the device passcode.
Stored values are not kept in the Secure Enclave: only keys created with
`kSecAttrTokenIDSecureEnclave` are, and crossvault does not create any.

## Options

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    ios: IOSOptions(
      service: 'com.example.app',                     // kSecAttrService
      accessGroup: 'ABCDE12345.com.example.shared',   // optional
      accessibility: IOSAccessibility.afterFirstUnlockThisDeviceOnly,
      synchronizable: false,
    ),
  ),
);
```

| Accessibility | Readable | Leaves the device (backup to another device, iCloud sync) |
|---|---|---|
| `afterFirstUnlockThisDeviceOnly` (default) | after the first unlock since boot, also in the background | no |
| `whenUnlockedThisDeviceOnly` | only while unlocked | no |
| `whenPasscodeSetThisDeviceOnly` | only while unlocked and a passcode is set; removing the passcode deletes the item | no |
| `afterFirstUnlock` | after the first unlock since boot | yes |
| `whenUnlocked` | only while unlocked | yes |
| `always`, `alwaysThisDeviceOnly` | deprecated by Apple | |

Every write applies the configured accessibility and sync flag, also when
it replaces an item written by 1.x or by another library. Items that are
only read keep their class.

### iCloud Keychain sync (opt-in)

`synchronizable: true` makes new writes sync through iCloud Keychain to the
user's other devices. It is off by default and is rejected together with a
`*ThisDeviceOnly` class. Synced items leave the device, so do not sync keys
or database passphrases. See [IOS_MACOS_SETUP_QUICK.md][4].

Reads, updates and deletes find an item whatever its sync flag, so a key
always maps to one item.

## Sharing with extensions and other apps

Set `accessGroup` and list the same group in the entitlements of every
target that shares it (Xcode: **Signing & Capabilities → Keychain
Sharing**):

```xml
<key>keychain-access-groups</key>
<array>
    <string>$(AppIdentifierPrefix)com.example.shared</string>
</array>
```

Pass the group with the team ID prefix in Dart:
`IOSOptions(accessGroup: 'ABCDE12345.com.example.shared')`. A group that is
not in the entitlements fails with `missingEntitlement`.

Without `accessGroup`, items go to the app's default group (the first
`keychain-access-groups` entry, otherwise the app ID). Note that reads
without `accessGroup` search every group the app can access.

## Moving from flutter_secure_storage

flutter_secure_storage stores the same shape: a generic password with
service `flutter_secure_storage_service` (its `accountName` option),
account = key, value as UTF-8, and the access group from its `groupId`
option. Read those items in place:

```dart
const fss = CrossvaultConfig(
  ios: IOSOptions(
    service: 'flutter_secure_storage_service',
    accessGroup: 'ABCDE12345.com.example.shared', // only if you set groupId
  ),
);
final token = await vault.getValue('token', config: fss);
final everything = await vault.readAll(config: fss);
```

Its items usually carry `kSecAttrAccessibleWhenUnlocked` (its default),
which is not readable in the background and may move to another device.
A `setValue` through crossvault rewrites the item with the configured
class. The example app's integration test writes an item the way
flutter_secure_storage does and reads it back.

## Require authentication

`requireAuthentication` (2.2.0) stores the item with a
`SecAccessControl`: `.userPresence` for `biometricOrDeviceCredential`
(Face ID, Touch ID or the passcode), `.biometryCurrentSet` for
`biometricOnly` (enrolled biometrics only; a biometric change makes the
item unreadable, reported as `keyInvalidated`).

- Add `NSFaceIDUsageDescription` to `Info.plist`; without it, Face ID
  reads fail.
- Protected writes do not prompt. `getValue` and `readAll` prompt, with
  `AuthenticationPrompt.reason` and `cancelLabel`; one prompt covers a
  whole `readAll`. `existsKey`, `deleteValue` and `deleteAll` never prompt.
- No passcode set: `setValue` throws `keystoreUnavailable`.
- Not with `synchronizable: true` (`invalidArgument`).
- `authenticationAvailability()` uses `LAContext.canEvaluatePolicy` and
  never prompts.

## Errors

| Keychain status | `CrossvaultErrorCode` |
|---|---|
| `errSecItemNotFound` | none: `getValue` returns `null`, `existsKey` returns `false`, deletes succeed |
| `errSecInteractionNotAllowed` (device locked) | `deviceLocked` |
| `errSecAuthFailed`, `errSecUserCanceled`, `errSecInteractionRequired` | `authFailed` |
| `errSecDecode`, value not UTF-8 | `dataCorrupted` |
| `errSecMissingEntitlement` (-34018) | `missingEntitlement` |
| `errSecParam`, bad options | `invalidArgument` |
| `errSecDiskFull` | `storageFull` |
| `errSecDataTooLarge` | `valueTooLarge` |
| `errSecNotAvailable`, `errSecNoSuchKeychain` | `keystoreUnavailable` |
| anything else | `unknown` |

`CrossvaultException.nativeStatus` carries the OSStatus and `nativeType`
is `NSOSStatusErrorDomain`. `existsKey` on a locked device throws
`deviceLocked`; it never reports a locked item as missing.

## Threading

Keychain calls run on one serial background queue shared by every Flutter
engine in the process, never on the main thread. Results are delivered on
the main thread.

[1]: https://pub.dev/packages/crossvault
[2]: https://flutter.dev/to/endorsed-federated-plugin
[3]: https://github.com/alex-melnyk/crossvault/blob/main/crossvault/STORAGE_LAYOUT.md
[4]: https://github.com/alex-melnyk/crossvault/blob/main/crossvault/IOS_MACOS_SETUP_QUICK.md
