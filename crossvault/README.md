<div align="center">
  <img src="logo.svg" alt="Crossvault Logo" width="200"/>

  # Crossvault

  **Secure storage for Flutter on iOS, macOS, Android and Windows**

  [![pub package](https://img.shields.io/pub/v/crossvault.svg)](https://pub.dev/packages/crossvault)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)
</div>

---

Crossvault stores small secrets (tokens, keys, database passphrases) in the
platform's own key store. The defaults keep every value on the device and
never lose a value without telling the app.

| Platform | Storage | Default protection |
|---|---|---|
| iOS | Keychain generic passwords | `afterFirstUnlockThisDeviceOnly`, no iCloud sync |
| macOS | Data-protection Keychain | `afterFirstUnlockThisDeviceOnly`, no iCloud sync |
| Android | AES-256-GCM, key in Android Keystore | key never leaves Keystore; store excluded from backup |
| Windows | DPAPI-encrypted files in `%LOCALAPPDATA%` | per user, does not roam |
| Web | AES-256-GCM (Web Crypto), non-extractable key in IndexedDB | this origin only; no protection against XSS (see [Web](#web)) |

> 2.0 changes defaults and error handling. Coming from 1.x? Read
> [MIGRATION.md](MIGRATION.md).

## Install

```yaml
dependencies:
  crossvault: ^2.0.0
```

## Use

```dart
import 'package:crossvault/crossvault.dart';

final vault = Crossvault();

await vault.setValue('api_token', token);
final value = await vault.getValue('api_token'); // null if missing
final exists = await vault.existsKey('api_token');
await vault.deleteValue('api_token');

// Groups of keys
await vault.setValue('account:42:token', token);
await vault.setValue('account:42:db_key', dbKey);
final account = await vault.readAll(prefix: 'account:42:');
await vault.deleteAll(prefix: 'account:42:');

// Everything in this store
final all = await vault.readAll();
await vault.deleteAll();
```

## Errors

Every method throws only `CrossvaultException`. `getValue` returns `null`
only when the key does not exist: a value that exists but cannot be read
throws, so the app never mistakes "locked" or "broken" for "missing".

```dart
try {
  final passphrase = await vault.getValue('db_passphrase');
} on CrossvaultException catch (e) {
  switch (e.code) {
    case CrossvaultErrorCode.deviceLocked:
      // Still there. Retry after the user unlocks the device.
      break;
    case CrossvaultErrorCode.keyInvalidated:
    case CrossvaultErrorCode.dataCorrupted:
      // Gone for good. Sign the user in again.
      break;
    default:
      rethrow;
  }
}
```

| Code | Meaning |
|---|---|
| `itemNotFound` | An operation that needs an existing item found none |
| `authFailed` | User authentication failed or was cancelled |
| `deviceLocked` | The device is locked; the value still exists |
| `keystoreUnavailable` | The key store or secure hardware cannot be used right now |
| `keyInvalidated` | The encryption key is gone; stored values cannot be decrypted |
| `dataCorrupted` | A stored value cannot be decrypted or decoded |
| `storageFull` | The disk or store is full |
| `valueTooLarge` | The value is too large for the selected backend |
| `missingEntitlement` | The app lacks the entitlement or signing the store needs (Apple) |
| `invalidArgument` | Bad key, value or option combination |
| `unsupported` | Not supported on this platform |
| `unknown` | Anything else; see `nativeStatus` |

## Configure

Set options once at start-up; each call can override single fields.

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    ios: IOSOptions(
      service: 'com.example.app',
      accessGroup: 'ABCDE12345.com.example.shared', // optional
    ),
    macos: MacOSOptions(service: 'com.example.app'),
    android: AndroidOptions(sharedPreferencesName: 'example_vault'),
    windows: WindowsOptions(prefix: 'example_vault'),
    web: WebOptions(prefix: 'example_vault'),
  ),
);

await vault.setValue(
  'session',
  json,
  config: const CrossvaultConfig(
    ios: IOSOptions(accessibility: IOSAccessibility.whenUnlockedThisDeviceOnly),
  ),
);
```

| Option | Default | Notes |
|---|---|---|
| `IOSOptions.service` / `MacOSOptions.service` | `io.alexmelnyk.crossvault` | `flutter_secure_storage_service` reads items written by flutter_secure_storage |
| `accessGroup` | `null` | Shares items with your other apps and extensions |
| `accessibility` | `afterFirstUnlockThisDeviceOnly` | `*ThisDeviceOnly` values never leave the device |
| `synchronizable` | `false` | `true` syncs through iCloud Keychain; not allowed with `*ThisDeviceOnly` |
| `MacOSOptions.useDataProtectionKeychain` | `true` | Needs a signed app; unsigned builds get `missingEntitlement` |
| `MacOSOptions.migrateFromFileKeychain` | `true` | Moves 1.x items from the login keychain |
| `AndroidOptions.sharedPreferencesName` | `crossvault_secure_storage` | Each name is a separate store with its own key |
| `AndroidOptions.resetOnError` | `false` | `true` wipes a store whose key is gone, and still throws |
| `AndroidOptions.backend` | `keystore` | `encryptedSharedPreferences` keeps the 1.x format |
| `AndroidOptions.migrateFromEncryptedSharedPreferences` | `true` | Moves 1.x data into the Keystore backend |
| `WindowsOptions.prefix` | `crossvault` | Store namespace |
| `WindowsOptions.backend` | `dpapiFile` | `credentialManager` keeps the 1.x format (about 1280 characters per value) |
| `WindowsOptions.migrateFromCredentialManager` | `true` | Moves 1.x Credential Manager entries |
| `WindowsOptions.storageDirectory` | `null` | Absolute path; default under `%LOCALAPPDATA%` |
| `WindowsOptions.useTPM` | `false` | Throws if the TPM is not usable; no silent fallback |
| `WebOptions.prefix` | `crossvault` | Store namespace: the IndexedDB database `crossvault:<prefix>` |

## Guarantees

- Values stay on the device unless you opt in (`synchronizable: true`).
- No silent data loss: errors are thrown, `resetOnError` is off by default,
  and even when it is on the call still throws with `storeReset == true`.
- Calls from all `Crossvault` instances in an isolate run one at a time, in
  call order. The native side serializes calls from all isolates and engines
  in the process.
- `setValue` completes after the value is durably stored.
- Native code in the host app can read the same items: the storage layout is
  a stable contract, see [STORAGE_LAYOUT.md](STORAGE_LAYOUT.md).

## Platform setup

- **iOS:** add `keychain-access-groups` to the entitlements only if you use
  `accessGroup`.
- **macOS:** sign the app (the data-protection keychain needs an
  application identifier); add `keychain-access-groups` when you use
  `accessGroup`. Quick guide: [IOS_MACOS_SETUP_QUICK.md](IOS_MACOS_SETUP_QUICK.md).
- **Android:** exclude the crossvault files from Auto Backup and device
  transfer. A restored copy can never be decrypted, because Keystore keys
  are not backed up.
- **Windows:** nothing to set up.
- **Web:** serve the app over HTTPS (or `localhost`); see [Web](#web).

### Web

Values are encrypted with AES-256-GCM through Web Crypto. Each store
(`WebOptions.prefix`) is an IndexedDB database with its own
non-extractable key. Works with dart2js and dart2wasm. Know the limits:

- It protects values at rest and from other origins. It does **not**
  protect against script running on your own origin (XSS, a compromised
  dependency): that script can use the key to decrypt every value.
- Clearing site data deletes the values and the key. Private windows lose
  them when they close.
- Web Crypto needs a secure context: HTTPS or `localhost`. Elsewhere every
  call throws `unsupported`.

Details are in each platform package's README:
[iOS](../crossvault_ios/README.md),
[macOS](../crossvault_macos/README.md),
[Android](../crossvault_android/README.md),
[Windows](../crossvault_windows/README.md),
[Web](../crossvault_web/README.md).

## Testing your app

Use the in-memory fake:

```dart
import 'package:crossvault_platform_interface/testing.dart';

setUp(() {
  CrossvaultPlatform.instance = FakeCrossvaultPlatform();
});
```

## Packages

| Package | Description |
|---|---|
| [crossvault](.) | App-facing API |
| [crossvault_platform_interface](../crossvault_platform_interface) | Shared interface, options, errors and method-channel contract |
| [crossvault_android](../crossvault_android) | Android implementation |
| [crossvault_ios](../crossvault_ios) | iOS implementation |
| [crossvault_macos](../crossvault_macos) | macOS implementation |
| [crossvault_windows](../crossvault_windows) | Windows implementation |
| [crossvault_web](../crossvault_web) | Web implementation |

## Development

From the repository root:

```bash
bash tool/link_local_packages.sh   # resolve the packages from this checkout
cd crossvault && flutter test
cd example && flutter test integration_test -d <device>
```

## License

MIT, see [LICENSE](LICENSE).
