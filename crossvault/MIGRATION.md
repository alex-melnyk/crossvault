# Migrating from 1.x to 2.0

2.0 changes defaults so that secrets stay on the device and are never lost
without the app knowing. Most apps only need to update the version and
handle `CrossvaultException`.

```yaml
dependencies:
  crossvault: ^2.0.0
```

## What changes for every app

### Errors are typed

Every method now throws only `CrossvaultException`. Before, you got a
`PlatformException` with `KEYCHAIN_ERROR`, `STORAGE_ERROR` or
`CREDENTIAL_ERROR`.

```dart
// 1.x
try {
  await vault.getValue('token');
} on PlatformException catch (e) { ... }

// 2.0
try {
  await vault.getValue('token');
} on CrossvaultException catch (e) {
  switch (e.code) {
    case CrossvaultErrorCode.deviceLocked:
      // The value exists; try again after the user unlocks the device.
      break;
    case CrossvaultErrorCode.keyInvalidated:
    case CrossvaultErrorCode.dataCorrupted:
      // The value is gone for good.
      break;
    default:
      rethrow;
  }
}
```

`getValue` returns `null` only when the key does not exist, and
`existsKey` returns `false` only in that case. In 1.x a locked device or a
broken key store could also look like "no value". If your app creates a new
secret (for example a database passphrase) when `getValue` returns `null`,
2.0 makes that safe: an unreadable secret now throws instead.

### Calls are serialized

All `Crossvault` instances share one queue; calls run one at a time in the
order they were made. No code change is needed.

### Keys are validated

Empty keys and keys with control characters (U+0000–U+001F, U+007F) throw
`CrossvaultException(invalidArgument)`.

### New methods

```dart
final all = await vault.readAll();                      // whole store
final account = await vault.readAll(prefix: 'acct:42:');
await vault.deleteAll(prefix: 'acct:42:');              // only these keys
await vault.deleteAll();                                // whole store, as before
```

### Options merge field by field

A per-call `CrossvaultConfig` used to replace the global options of that
platform completely. Now only the fields you set in the per-call options
override the global ones:

```dart
await Crossvault.init(config: const CrossvaultConfig(
  ios: IOSOptions(service: 'my.app', accessGroup: 'TEAM.my.app.shared'),
));

// 1.x: service and accessGroup were dropped for this call.
// 2.0: service and accessGroup are kept; only accessibility changes.
await vault.setValue('k', 'v', config: const CrossvaultConfig(
  ios: IOSOptions(accessibility: IOSAccessibility.whenUnlockedThisDeviceOnly),
));
```

## iOS and macOS

| | 1.x | 2.0 |
|---|---|---|
| Accessibility | always `afterFirstUnlock` (option ignored) | from the option, default `afterFirstUnlockThisDeviceOnly` |
| `synchronizable` | ignored | applied, default `false` |
| Service | fixed `io.alexmelnyk.crossvault` | `service` option, same default |
| macOS keychain | file-based login keychain | data-protection keychain (`useDataProtectionKeychain: true`) |

- Existing items stay readable. They keep their old accessibility class until
  they are written again; the next `setValue` moves them to the configured
  class.
- `synchronizable: true` together with a `*ThisDeviceOnly` accessibility is
  rejected. If you really want iCloud Keychain sync, pick a class without
  `ThisDeviceOnly` and accept that the item leaves the device.
- `IOSAccessibility.always` and `alwaysThisDeviceOnly` (and the macOS
  equivalents) are deprecated by Apple and here.
- **macOS:** the data-protection keychain needs a signed app with an
  application identifier; add `keychain-access-groups` to the entitlements
  when you use `accessGroup`. Unsigned and ad-hoc signed builds get
  `CrossvaultErrorCode.missingEntitlement`. Items written by 1.x are moved
  from the file-based keychain on first read (`migrateFromFileKeychain`).
  To keep the 1.x behaviour, pass `MacOSOptions(useDataProtectionKeychain:
  false)`.
- **Moving from flutter_secure_storage:** pass
  `service: 'flutter_secure_storage_service'` (and the same access group) to
  read its items in place.

## Android

| | 1.x | 2.0 |
|---|---|---|
| `resetOnError` default | `true` (wipes the store silently) | `false` (throws) |
| Backend | `EncryptedSharedPreferences` (deprecated library) | Android Keystore AES-GCM (`AndroidStorageBackend.keystore`) |
| Writes | `apply()` (asynchronous) | `commit()`; `setValue` returns after the data is on disk |
| Several `sharedPreferencesName`s | the first one won | each name is its own store |

- Existing data is migrated on first use of each store
  (`migrateFromEncryptedSharedPreferences: true`). The old file is deleted
  only after every value was copied and read back.
- With `resetOnError: true` the store is still wiped on an unrecoverable key
  error, but the call now throws, with `CrossvaultException.storeReset ==
  true`.
- **Backup:** remove any `<include>` of crossvault files from your backup
  rules and exclude them instead (see the crossvault_android README). A
  restored file can never be decrypted.
- To stay on the 1.x format for now:
  `AndroidOptions(backend: AndroidStorageBackend.encryptedSharedPreferences)`.

## Windows

| | 1.x | 2.0 |
|---|---|---|
| Storage | Credential Manager, about 1280 characters per value | DPAPI-encrypted files under `%LOCALAPPDATA%`, no practical limit |
| `persist: enterprise` | roams with the domain profile | rejected (`invalidArgument`) |
| TPM failure | returned `""` or fell back to DPAPI silently | throws |

- Existing Credential Manager entries are moved into the file store on
  first read (`migrateFromCredentialManager: true`).
- To stay on Credential Manager:
  `WindowsOptions(backend: WindowsStorageBackend.credentialManager)`.
  Values over 2560 bytes then throw `valueTooLarge`.

## For platform implementers

- `CrossvaultPlatform` has two new methods, `readAll` and the `prefix`
  parameter of `deleteAll`. Extend `MethodChannelCrossvault` to get the
  payloads and error mapping for free.
- The method-channel contract (argument keys, error codes) is documented in
  `CrossvaultChannel` and `CrossvaultErrorCode`.
- The storage layout is in [STORAGE_LAYOUT.md](STORAGE_LAYOUT.md).
