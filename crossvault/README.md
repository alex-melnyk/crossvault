<div align="center">
  <img src="logo.svg" alt="Crossvault Logo" width="200"/>

  # Crossvault

  **Secure storage for Flutter on iOS, macOS, Android, Windows, Linux and web**

  [![pub package](https://img.shields.io/pub/v/crossvault.svg)](https://pub.dev/packages/crossvault)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)
</div>

---

Crossvault stores small secrets (tokens, keys, database passphrases) in the
platform's own key store. The defaults keep every value on the device and
never lose a value without telling the app.

| Platform | Where values live | What that means |
|---|---|---|
| iOS | Keychain | Readable after the first unlock since the phone last restarted, including in the background. Never leaves the phone: not synced, not restored to a new phone, so the app signs in again there. |
| macOS | Data-protection Keychain | Same as iOS. Needs a signed app. |
| Android | Encrypted with a key held in Android Keystore | The key can't leave the device's secure hardware. Excluded from backups, so a new phone starts empty. |
| Windows | Encrypted files under the user's profile | Only this Windows user on this PC can decrypt them. They don't roam to other PCs. |
| Linux | The desktop keyring (GNOME Keyring or KWallet) | Unlocked when the user logs in. Not available without a desktop keyring. |
| Web | Encrypted in the browser's IndexedDB storage | Safe from other sites and from copies of the disk, but not from scripts running on your own site. Clearing site data deletes everything. |

<!-- Diagram sources: doc/how-it-works.svg and doc/read-results.svg. Edit the SVG files directly. -->
<p align="center"><img src="https://raw.githubusercontent.com/alex-melnyk/crossvault/main/crossvault/doc/how-it-works.svg" alt="How a call flows: your app calls crossvault, which runs one call at a time and throws typed errors. The platform interface picks the options for this platform, and the platform package stores the value: Keychain on iOS and macOS, AES-256-GCM with a key in Android Keystore on Android, DPAPI-encrypted files on Windows, the Secret Service keyring on Linux, and Web Crypto with IndexedDB on the web."/></p>

> 2.0 changes defaults and error handling. Coming from 1.x? Read
> [MIGRATION.md](MIGRATION.md).

## Install

```yaml
dependencies:
  crossvault: ^2.2.0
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

<p align="center"><img src="https://raw.githubusercontent.com/alex-melnyk/crossvault/main/crossvault/doc/read-results.svg" alt="What getValue returns: the value when it is stored and readable; null when the key is not stored. Otherwise it throws CrossvaultException: deviceLocked when the device or keyring is locked (the value is still there, retry after unlock); keyInvalidated when the encryption key is gone (the value is lost, sign in again); dataCorrupted when the value cannot be decrypted (the value is lost, delete it and sign in again); keystoreUnavailable or unsupported when the store cannot be used here (handle it or fall back)."/></p>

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
| `authFailed` | The user cancelled or failed the authentication prompt, or it could not be shown (app in the background); the value still exists |
| `deviceLocked` | The device is locked; the value still exists |
| `keystoreUnavailable` | The key store or secure hardware cannot be used right now, or `requireAuthentication` needs a screen lock, biometrics or Windows Hello that is not set up |
| `keyInvalidated` | The encryption key is gone; stored values cannot be decrypted. For protected values: biometrics, the screen lock or Windows Hello changed |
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
    linux: LinuxOptions(prefix: 'example_vault'),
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
| `LinuxOptions.prefix` | `null` (the application ID) | Store namespace |
| `LinuxOptions.collection` | `default` | Secret Service collection: `default`, `session` or an object path |
| `requireAuthentication` | `none` | On `CrossvaultConfig` or any platform's options; see [Require authentication](#require-authentication) |
| `authenticationPrompt` | English defaults | Title, subtitle, reason and cancel label of the prompt |

### Require authentication

A value saved with `requireAuthentication` can be read only after the user
passes Face ID, Touch ID, a fingerprint, the device passcode or Windows
Hello. The protection is fixed when the value is written:

```dart
final availability = await vault.authenticationAvailability();
if (availability.supports(CrossvaultAuthentication.biometricOrDeviceCredential)) {
  await vault.setValue(
    'db_passphrase',
    passphrase,
    config: const CrossvaultConfig(
      requireAuthentication: CrossvaultAuthentication.biometricOrDeviceCredential,
      authenticationPrompt: AuthenticationPrompt(
        title: 'Unlock your notes',
        reason: 'Your notes are encrypted on this device.',
      ),
    ),
  );
}

// Shows the prompt; throws authFailed if the user cancels.
final passphrase = await vault.getValue(
  'db_passphrase',
  config: const CrossvaultConfig(
    authenticationPrompt: AuthenticationPrompt(reason: 'Open your notes'),
  ),
);
```

| Level | Who can unlock |
|---|---|
| `none` | Default: no prompt |
| `biometricOrDeviceCredential` | Biometrics or the device passcode / PIN / Windows Hello PIN |
| `biometricOnly` | Biometrics enrolled now; adding or removing one invalidates the value (`keyInvalidated`). Not on Windows (`unsupported`) |

How a store behaves:

- A store mixes protected and plain values. `requireAuthentication` is read
  by `setValue` only; a plain write over a protected value makes it plain.
- `getValue` of a protected value shows the prompt. `readAll` returns plain
  and protected values together and shows at most one prompt per protection
  level; if the user cancels, the whole call throws `authFailed`.
- `existsKey`, `deleteValue`, `deleteAll` and `authenticationAvailability`
  never prompt.
- A protected write prompts on Android and Windows (the key is used to
  encrypt), not on iOS and macOS.
- No screen lock, biometrics or Windows Hello set up: `setValue` throws
  `keystoreUnavailable` and stores nothing. There is no silent fallback to a
  plain value.
- Linux and web have no such prompt: `setValue` with `requireAuthentication`
  throws `unsupported`, and `authenticationAvailability` returns `none`.
- Not combinable with iCloud sync (`synchronizable`), the macOS file
  keychain (`useDataProtectionKeychain: false`), or the 1.x backends on
  Android and Windows: such options are rejected with `invalidArgument` on
  every call, like other invalid combinations.
- `importFromFlutterSecureStorage` writes plain values, even when
  `Crossvault.init` sets `requireAuthentication`, unless its own `config`
  sets it. See [Import from flutter_secure_storage](#import-from-flutter_secure_storage).

| Platform | Mechanism | Prompt text used |
|---|---|---|
| iOS, macOS | Keychain access control (`.userPresence` or `.biometryCurrentSet`), no iCloud sync | `reason`, `cancelLabel` |
| Android | A Keystore key per store and level that needs authentication, used through BiometricPrompt | `title`, `subtitle`, `reason`, `cancelLabel` |
| Windows | Windows Hello (KeyCredentialManager) key per store | None: Windows shows its own text |

Platform setup is in [Platform setup](#platform-setup). Each prompt needs a
person, so test protected values on a real device; the in-memory fake
simulates them (see [Testing your app](#testing-your-app)).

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
  `accessGroup`. Add `NSFaceIDUsageDescription` to `Info.plist` if you use
  `requireAuthentication`.
- **macOS:** sign the app (the data-protection keychain needs an
  application identifier); add `keychain-access-groups` when you use
  `accessGroup`. Quick guide: [IOS_MACOS_SETUP_QUICK.md](IOS_MACOS_SETUP_QUICK.md).
- **Android:** exclude the crossvault files from Auto Backup and device
  transfer. A restored copy can never be decrypted, because Keystore keys
  are not backed up. For `requireAuthentication`, `MainActivity` must extend
  `FlutterFragmentActivity` (otherwise protected calls throw `unsupported`).
- **Windows:** nothing to set up. `requireAuthentication` needs Windows Hello
  (a PIN, face or fingerprint) set up for the user.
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
- **Linux:** install `libsecret-1-dev` to build; users need `libsecret-1-0`
  and a running Secret Service (GNOME Keyring, or KWallet with its Secret
  Service interface). Without one, calls throw `keystoreUnavailable`; there
  is no fallback to plain files. Snap: connect the `password-manager-service`
  plug. Flatpak: add `--talk-name=org.freedesktop.secrets`. Values are as
  safe as the user's keyring, which unlocks at login; a locked keyring shows
  the unlock prompt, and refusing it throws `authFailed`.

Details are in each platform package's README:
[iOS](../crossvault_ios/README.md),
[macOS](../crossvault_macos/README.md),
[Android](../crossvault_android/README.md),
[Windows](../crossvault_windows/README.md),
[Web](../crossvault_web/README.md).
[Linux](../crossvault_linux/README.md).

## crossvault vs flutter_secure_storage

Both plugins keep small secrets in the platform's key store on the same six
platforms. This table compares crossvault 2.2.0 with
[flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage)
11.2.0 (checked against its
[source at that tag](https://github.com/juliansteenbakker/flutter_secure_storage/tree/flutter_secure_storage-v11.2.0)).
It is updated with each crossvault release.

| | crossvault 2.2.0 | flutter_secure_storage 11.2.0 |
|---|---|---|
| Platforms | Android, iOS, macOS, Windows, Linux, web | The same six |
| Error model | Only `CrossvaultException`, with a `CrossvaultErrorCode` that means the same on every platform, plus the native status | `PlatformException` with each platform's own codes and messages; on Windows, `WindowsException` or `FormatException` from Dart |
| `null` only when the key is missing | Yes. A value that exists but cannot be read throws; nothing is deleted unless you opt in (`resetOnError` on Android) | No. On Android, `resetOnError` (default `true`) deletes a value it cannot decrypt and the read returns `null`. On Windows, a file that cannot be decrypted is deleted and the call throws |
| `readAll` / `deleteAll` by key prefix | Yes (`prefix:`) | No, the whole store |
| Default iOS accessibility | `afterFirstUnlockThisDeviceOnly`: readable in the background after the first unlock; never leaves the device | `unlocked` (`kSecAttrAccessibleWhenUnlocked`): not readable while the phone is locked; can move to a new phone through an encrypted backup |
| Android backup | The app must exclude the store (README shows the rules). A restored store throws `keyInvalidated`; nothing is wiped | The app must disable or exclude backup (README). A restored store cannot be decrypted; with the default `resetOnError` it is deleted |
| Biometrics | iOS and macOS (Keychain access control), Android (BiometricPrompt), Windows Hello (biometrics or PIN, not biometrics only). Linux and web throw `unsupported` | iOS and macOS (`accessControlFlags`), Android (`AndroidOptions.biometric`, Android 9+). None on Windows, Linux and web |
| Windows storage and value size | One DPAPI-encrypted file per key under `%LOCALAPPDATA%`, written atomically; no size limit; optional TPM | All values in one DPAPI-encrypted JSON file (`flutter_secure_storage.dat`) in the app support folder, rewritten on every write; no per-value limit |
| Documented storage layout | [STORAGE_LAYOUT.md](STORAGE_LAYOUT.md), for every platform | No layout document; crossvault's notes on it are in [FLUTTER_SECURE_STORAGE_FORMATS.md](FLUTTER_SECURE_STORAGE_FORMATS.md) |
| Import of existing data | `importFromFlutterSecureStorage` reads flutter_secure_storage 9.x to 11.x data natively | Not applicable |

Where flutter_secure_storage is ahead: it has a far larger user base and
many years of use in production apps, so more edge cases have been found
and fixed there. It also has change listeners (`registerListener`), more
Keychain access-control combinations (for example `devicePasscode`, `and`,
`or`), and more Android options, such as a prompt for every biometric
operation. crossvault is newer and has far fewer users.

Switching: [MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md](MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md).

## Import from flutter_secure_storage

`importFromFlutterSecureStorage` copies an app's
[flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage)
values (9.x to 11.x) into crossvault in one call. Each platform reads
flutter_secure_storage's own layout natively, so the app does not need that
plugin any more.

```dart
final report = await vault.importFromFlutterSecureStorage(
  deleteSource: true, // delete the old values once all are in crossvault
);
if (!report.isComplete) {
  // report.failed: key -> CrossvaultException; the source was kept.
}
```

* It is safe to call on every start: keys that already exist in crossvault
  are skipped (`report.skipped`) unless `overwrite: true`.
* Every value is read back after it is written. With `deleteSource: true`
  the source is deleted only when no key failed, and only the keys that
  were imported or skipped. A failed delete is reported in
  `report.deleteError`, not thrown.
* It throws only when the source cannot be read at all, for example a
  locked keyring. Values are written to the store of `config` (or the
  configured default).
* Imported values are plain: `requireAuthentication` from `Crossvault.init`
  is not applied, so an import on start-up shows no prompt and also works
  on Linux and the web. To protect them, pass it in the call:

  ```dart
  await vault.importFromFlutterSecureStorage(
    config: const CrossvaultConfig(
      requireAuthentication: CrossvaultAuthentication.biometricOrDeviceCredential,
    ),
  );
  ```

  Protected values are then checked with one `readAll` (one prompt per
  protection level) instead of one read per key. Android and Windows also
  prompt on each protected write, so protect large imports later, or keep
  them plain. A cancelled check reports the written keys as failed and
  keeps the source.
* Skipping an existing key never prompts (`existsKey` does not). With
  `overwrite: true`, a protected crossvault value is replaced by the plain
  flutter_secure_storage value unless the call sets `requireAuthentication`.
* If the app used non-default flutter_secure_storage options, describe
  them with `FlutterSecureStorageSource`: for example `accountName` and
  `groupId` (iOS, macOS), `storageNamespace` or `sharedPreferencesName` and
  `preferencesKeyPrefix` (Android), `webPublicKey`, `webWrapKey` and
  `webUseSessionStorage` (web).

Not imported: Apple Secure Enclave values (`useSecureEnclave`), Android
values behind a biometric prompt (`enforceBiometrics`, reported as
`authFailed`), and Linux values in a Flatpak or Snap file backend. Every
format, with the flutter_secure_storage versions that wrote it, is in
[FLUTTER_SECURE_STORAGE_FORMATS.md](FLUTTER_SECURE_STORAGE_FORMATS.md).

The whole switch, with the API mapping and a checklist, is in
[MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md](MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md).

## Testing your app

Use the in-memory fake:

```dart
import 'package:crossvault_platform_interface/testing.dart';

setUp(() {
  CrossvaultPlatform.instance = FakeCrossvaultPlatform();
});
```

For protected values, set `availability` on the fake to simulate a device
without biometrics, and `authenticate` to accept or cancel prompts; the
prompts shown are in `prompts`.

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
| [crossvault_linux](../crossvault_linux) | Linux implementation |

## Development

From the repository root:

```bash
bash tool/link_local_packages.sh   # resolve the packages from this checkout
cd crossvault && flutter test
cd example && flutter test integration_test -d <device>
```

## License

MIT, see [LICENSE](LICENSE).
