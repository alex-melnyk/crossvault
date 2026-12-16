<div align="center">
  <img src="crossvault/logo.svg" alt="Crossvault Logo" width="160"/>

  # Crossvault

  **Secure storage for Flutter on iOS, macOS, Android, Windows, Linux and web**

  [![pub package](https://img.shields.io/pub/v/crossvault.svg)](https://pub.dev/packages/crossvault)
  [![CI](https://github.com/alex-melnyk/crossvault/actions/workflows/ci.yml/badge.svg)](https://github.com/alex-melnyk/crossvault/actions/workflows/ci.yml)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
</div>

---

Crossvault stores small secrets (tokens, keys, database passphrases) in each
platform's own key store. Values stay on the device by default, and a value
is never lost without the app being told.

| Platform | Where values live | What that means |
|---|---|---|
| iOS | Keychain | Readable after the first unlock since the phone last restarted, including in the background. Never leaves the phone: not synced, not restored to a new phone, so the app signs in again there. |
| macOS | Data-protection Keychain | Same as iOS. Needs a signed app. |
| Android | Encrypted with a key held in Android Keystore | The key can't leave the device's secure hardware. Excluded from backups, so a new phone starts empty. |
| Windows | Encrypted files under the user's profile | Only this Windows user on this PC can decrypt them. They don't roam to other PCs. |
| Linux | The desktop keyring (GNOME Keyring or KWallet) | Unlocked when the user logs in. Not available without a desktop keyring. |
| Web | Encrypted in the browser's IndexedDB storage | Safe from other sites and from copies of the disk, but not from scripts running on your own site. Clearing site data deletes everything. |

<p align="center"><img src="crossvault/doc/how-it-works.svg" alt="How a call flows: your app calls crossvault, which runs one call at a time and throws typed errors. The platform interface picks the options for this platform, and the platform package stores the value: Keychain on iOS and macOS, AES-256-GCM with a key in Android Keystore on Android, DPAPI-encrypted files on Windows, the Secret Service keyring on Linux, and Web Crypto with IndexedDB on the web."/></p>

```yaml
dependencies:
  crossvault: ^2.2.0
```

```dart
final vault = Crossvault();
await vault.setValue('api_token', token);
final value = await vault.getValue('api_token'); // null if missing
```

<p align="center"><img src="crossvault/doc/read-results.svg" alt="What getValue returns: the value when it is stored and readable; null when the key is not stored. Otherwise it throws CrossvaultException: deviceLocked when the device or keyring is locked (the value is still there, retry after unlock); keyInvalidated when the encryption key is gone (the value is lost, sign in again); dataCorrupted when the value cannot be decrypted (the value is lost, delete it and sign in again); keystoreUnavailable or unsupported when the store cannot be used here (handle it or fall back)."/></p>

**Full documentation:** [crossvault/README.md](crossvault/README.md).
Coming from 1.x? Read [MIGRATION.md](crossvault/MIGRATION.md).

## crossvault vs flutter_secure_storage

Short version, against flutter_secure_storage 11.2.0. The full table, with
sources, is in [crossvault/README.md](crossvault/README.md#crossvault-vs-flutter_secure_storage).

| | crossvault 2.2.0 | flutter_secure_storage 11.2.0 |
|---|---|---|
| Errors | One `CrossvaultException` with the same codes on every platform | `PlatformException` with each platform's own codes |
| `null` only when missing | Yes; unreadable values throw and are kept | No; with the Android default `resetOnError`, unreadable values are deleted and read as `null` |
| `readAll` / `deleteAll` by prefix | Yes | No |
| Default iOS accessibility | `afterFirstUnlockThisDeviceOnly` | `unlocked` (when unlocked, can move to a new phone) |
| Biometrics | iOS, macOS, Android, Windows Hello | iOS, macOS, Android |
| Moving data in | `importFromFlutterSecureStorage()` | Not applicable |

flutter_secure_storage has a far larger user base and a longer production
record. Switching: [MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md](crossvault/MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md).

## Packages

This repository is a federated plugin. Apps depend only on `crossvault`; the
platform packages are pulled in automatically.

| Package | pub.dev | What it is |
|---|---|---|
| [crossvault](crossvault) | [![pub](https://img.shields.io/pub/v/crossvault.svg)](https://pub.dev/packages/crossvault) | App-facing API |
| [crossvault_platform_interface](crossvault_platform_interface) | [![pub](https://img.shields.io/pub/v/crossvault_platform_interface.svg)](https://pub.dev/packages/crossvault_platform_interface) | Shared interface, options, errors, in-memory fake for tests |
| [crossvault_android](crossvault_android) | [![pub](https://img.shields.io/pub/v/crossvault_android.svg)](https://pub.dev/packages/crossvault_android) | Android implementation |
| [crossvault_ios](crossvault_ios) | [![pub](https://img.shields.io/pub/v/crossvault_ios.svg)](https://pub.dev/packages/crossvault_ios) | iOS implementation |
| [crossvault_macos](crossvault_macos) | [![pub](https://img.shields.io/pub/v/crossvault_macos.svg)](https://pub.dev/packages/crossvault_macos) | macOS implementation |
| [crossvault_windows](crossvault_windows) | [![pub](https://img.shields.io/pub/v/crossvault_windows.svg)](https://pub.dev/packages/crossvault_windows) | Windows implementation |
| [crossvault_web](crossvault_web) | [![pub](https://img.shields.io/pub/v/crossvault_web.svg)](https://pub.dev/packages/crossvault_web) | Web implementation |
| [crossvault_linux](crossvault_linux) | [![pub](https://img.shields.io/pub/v/crossvault_linux.svg)](https://pub.dev/packages/crossvault_linux) | Linux implementation |

## Guides

- [Storage layout](crossvault/STORAGE_LAYOUT.md): where each platform keeps
  the values, so native code in the host app can read them.
- Platform setup: [iOS and macOS](crossvault/IOS_MACOS_SETUP_QUICK.md),
  [Android](crossvault/ANDROID_SETUP_QUICK.md),
  [Windows](crossvault/WINDOWS_SETUP_QUICK.md),
  [Linux](crossvault_linux/README.md#setup).
- [Migrating from flutter_secure_storage](crossvault/MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md).
- [Changelog](crossvault/CHANGELOG.md).

## Development

```bash
bash tool/link_local_packages.sh   # use the packages from this checkout
cd crossvault && flutter test
```

CI ([ci.yml](.github/workflows/ci.yml)) runs analysis, formatting and unit
tests for every package. On a pull request only the packages you changed
run; a change in `crossvault_platform_interface`, `tool/` or
`.github/workflows/` runs all of them. A manual run (Actions, "Run
workflow") of another branch picks packages the same way; tick `full` to run
everything.

Integration tests run locally, on the platform you changed, before you open
a pull request. From `crossvault/example`:

| Platform | Command |
|---|---|
| Android | `flutter test integration_test -d <emulator or phone>`, then `cd android && ./gradlew :crossvault_android:testDebugUnitTest` |
| iOS | `flutter test integration_test/plugin_integration_test.dart -d <simulator or iPhone>` |
| macOS | `flutter test integration_test/plugin_integration_test.dart -d macos` (signed: data-protection keychain; add `--dart-define=CROSSVAULT_IT_FILE_KEYCHAIN=true` for the file keychain), then `bash ../../crossvault_macos/test/swift/run_tests.sh` |
| Windows | `flutter test integration_test/plugin_integration_test.dart -d windows`, then `build\windows\x64\plugins\crossvault_windows\Debug\crossvault_windows_test.exe` |
| Linux | `flutter test integration_test/plugin_integration_test.dart -d linux` (needs a running Secret Service, such as GNOME Keyring) |
| Web | `flutter drive --driver=test_driver/integration_test.dart --target=integration_test/plugin_integration_test.dart -d chrome` |

On the iOS simulator, `--dart-define=CROSSVAULT_IT_BIOMETRICS=true` with
[tool/ci_biometrics.sh](tool/ci_biometrics.sh) running enrolls Face ID and
answers the `requireAuthentication` prompts. Touch ID, Android biometrics and
Windows Hello prompts are tested by hand on a device.

## License

MIT, see [LICENSE](LICENSE).
