# crossvault_macos

The macOS implementation of [`crossvault`][1]. Values are stored as
generic passwords in the data-protection Keychain (the iOS-style keychain).
By default they never leave the Mac: accessibility
`afterFirstUnlockThisDeviceOnly`, no iCloud Keychain sync.

This package is [endorsed][2]: depend on `crossvault` and it is included
automatically. Add it to your `pubspec.yaml` only if you import it directly.

Requires macOS 10.15 or later.

## What is stored

| Attribute | Value |
|---|---|
| `kSecClass` | `kSecClassGenericPassword` |
| `kSecAttrService` | `MacOSOptions.service`, default `io.alexmelnyk.crossvault` |
| `kSecAttrAccount` | the key |
| `kSecAttrAccessGroup` | `MacOSOptions.accessGroup`, or the app's default group |
| `kSecValueData` | the value as UTF-8 |
| `kSecAttrAccessible` | `MacOSOptions.accessibility`, default `afterFirstUnlockThisDeviceOnly` |
| `kSecAttrSynchronizable` | `MacOSOptions.synchronizable`, default `false` |
| `kSecUseDataProtectionKeychain` | `true` unless `useDataProtectionKeychain: false` |

The layout is a stable contract; see [STORAGE_LAYOUT.md][3]. Stored values
are not kept in the Secure Enclave.

## Signing and entitlements

The data-protection keychain needs a **signed app with an application
identifier** (a development or distribution certificate with a team).
Flutter's macOS template signs with your team once you pick one in Xcode
(**Runner → Signing & Capabilities → Team**).

`macos/Runner/DebugProfile.entitlements` and `Release.entitlements`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <!-- Only when you use MacOSOptions.accessGroup. -->
    <key>keychain-access-groups</key>
    <array>
        <string>$(AppIdentifierPrefix)com.example.shared</string>
    </array>
</dict>
</plist>
```

- App Sandbox is not required by the keychain, but Mac App Store apps need
  it and it does not limit the app's own keychain items.
- `keychain-access-groups` is needed only with `accessGroup`. Pass the
  group with the team ID in Dart: `MacOSOptions(accessGroup:
  'ABCDE12345.com.example.shared')`.
- `keychain-access-groups` is a restricted entitlement: the app needs a
  provisioning profile that grants it (Xcode does this for you when you add
  **Keychain Sharing**).

### Unsigned and debug builds

An unsigned or ad-hoc signed build (`CODE_SIGN_IDENTITY = "-"`, the default
of a new Flutter project, and CI runners without a certificate) cannot use
the data-protection keychain. Every call then throws
`CrossvaultException(missingEntitlement)` (`errSecMissingEntitlement`,
-34018). crossvault never falls back to the file keychain on its own.

Either sign the build with your team, or, for local development only,
use the file-based login keychain:

```dart
const devConfig = CrossvaultConfig(
  macos: MacOSOptions(useDataProtectionKeychain: false),
);
```

Items written that way stay in the login keychain; a later signed build
with the default options moves them (see below).

## Moving from 1.x (file keychain)

crossvault 1.x wrote to the file-based login keychain. With
`migrateFromFileKeychain: true` (the default), an item that is missing in
the data-protection keychain but exists in the file keychain with the same
service and account is:

1. copied to the data-protection keychain with the configured options,
2. read back and compared,
3. deleted from the file keychain.

A failed copy leaves the old item in place and throws. `getValue` and
`readAll` move items; `existsKey` reports them; `deleteValue` and
`deleteAll` delete both copies, so a deleted value cannot come back.
The option is ignored when `useDataProtectionKeychain` is `false`.

## Options

| Option | Default | Notes |
|---|---|---|
| `service` | `io.alexmelnyk.crossvault` | `flutter_secure_storage_service` reads flutter_secure_storage items |
| `accessGroup` | `null` | Needs `keychain-access-groups` |
| `accessibility` | `afterFirstUnlockThisDeviceOnly` | Enforced by the data-protection keychain only |
| `synchronizable` | `false` | iCloud Keychain sync, opt-in; needs the data-protection keychain and a class without `ThisDeviceOnly` |
| `useDataProtectionKeychain` | `true` | `false` uses the file keychain (1.x behaviour) |
| `migrateFromFileKeychain` | `true` | See above |

Every write applies the configured accessibility and sync flag, also when
it replaces an existing item. Reads, updates and deletes find an item
whatever its sync flag. With the file keychain, `accessibility` and
`synchronizable` are not written (that keychain does not support them).

## Moving from flutter_secure_storage

flutter_secure_storage writes the same shape (service
`flutter_secure_storage_service`, account = key, UTF-8 value). Its current
versions write to the data-protection keychain by default. Read its
items in place with `MacOSOptions(service: 'flutter_secure_storage_service')`.
If your app used its `usesDataProtectionKeychain: false`, add
`useDataProtectionKeychain: false` too, or keep the default and let
crossvault move the items.

## Require authentication

`requireAuthentication` (2.2.0) stores the item with a
`SecAccessControl`: `.userPresence` for `biometricOrDeviceCredential`
(Touch ID or the login password), `.biometryCurrentSet` for
`biometricOnly` (enrolled fingerprints only; a change makes the item
unreadable, reported as `keyInvalidated`).

- Needs the data-protection keychain (`useDataProtectionKeychain: true`,
  the default) and a signed app; the file keychain throws
  `invalidArgument`. Not with `synchronizable: true` either.
- Protected writes do not prompt. `getValue` and `readAll` prompt, with
  `AuthenticationPrompt.reason` and `cancelLabel`; one prompt covers a
  whole `readAll`. `existsKey`, `deleteValue` and `deleteAll` never prompt.
- `authenticationAvailability()` uses `LAContext.canEvaluatePolicy` and
  never prompts.

## Errors

Same mapping as iOS (see the [crossvault_ios README][4]); on macOS
`errSecMissingEntitlement` comes with a message about signing. `nativeStatus`
carries the OSStatus.

## Threading

Keychain calls run on one serial background queue shared by every Flutter
engine in the process, never on the main thread. Results are delivered on
the main thread.

[1]: https://pub.dev/packages/crossvault
[2]: https://flutter.dev/to/endorsed-federated-plugin
[3]: https://github.com/alex-melnyk/crossvault/blob/main/crossvault/STORAGE_LAYOUT.md
[4]: https://github.com/alex-melnyk/crossvault/blob/main/crossvault_ios/README.md#errors
